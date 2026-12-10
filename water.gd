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
@export var ocean_view_distance := 420.0                 # the sea / lake sheet fades out beyond this distance. Nothing is drawn as water far away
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

@export_group("Rivers and waterfalls")
@export var river_view_distance := 900.0               # rivers, ponds and waterfalls this close to you are drawn
@export var current_strength := 1.0                    # how hard a river pushes you downstream (0 = none)
@export var floating_gap := 4.0                         # water hanging more than this many metres above the ground (air underneath) is removed
@export_range(0.0, 2.0) var river_fullness := 1.0          # 0 = thin flat ribbon, 1 = full rivers that fill their banks with a crowned, rolling surface
@export_range(0.0, 2.0) var waterfall_fullness := 1.0      # 0 = a single flat sheet, 1 = thick layered falls with rippling, bulging water
@export var waterfall_mist := true                     # mist and spray where a river drops over a cliff, and bubbles at springs
@export_group("Ice")
@export var freezing := true                            # cold turns the water to ice: lakes, ponds, rivers and the sea freeze over once snow has settled
@export_range(0.0, 1.0) var freeze_snow_level := 0.45  # how much snow on the ground it takes before the water starts to freeze (0 = freezes at the first snowflake)
@export var freeze_seconds := 25.0                     # how long the freezing (and thawing) takes
@export var force_ice := false                        # tick this to keep everything frozen, for testing
@export var ice_color := Color(0.72, 0.87, 0.95)
@export var ice_walkable := true                      # you can walk on frozen lakes and the sea
@export_group("Flow")
@export var flow_response := 25.0                      # seconds the rivers and lakes take to rise and fall after rain or snowmelt
@export var rain_raises_water := true                  # rain, wet soil and melting snow swell the rivers and raise the lakes a little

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
uniform float ice = 0.0;
uniform float view_limit = 1600.0;
uniform vec3 ice_color : source_color = vec3(0.72, 0.87, 0.95);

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
	float far_fade = 1.0 - smoothstep(60.0, 900.0, length(VERTEX));
	float w1 = wave * (0.55 + 0.45 * far_fade);
	vec3 nrm = normalize(vec3((n1.xy * 0.8 + n2.xy * 0.6) * w1 + n3.xy * (0.25 + rain * 0.9) * far_fade * (0.4 + wave * 0.6), 1.0));
	nrm = normalize(mix(nrm, vec3(0.0, 0.0, 1.0), ice * 0.85));       // ice is flat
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

	float depth_k = smoothstep(0.0, 9.0, thick);                                  // a long, soft change from shallow to deep colour: no hard lines
	vec3 col = mix(shallow_color, deep_color, depth_k * 0.85);

	float foam_n = texture(normal_b, wpos / 3.0 + vec2(tm * 0.02)).x;
	float shore = 1.0 - smoothstep(0.0, 0.55 + 0.25 * sin(tm * 0.9 + wpos.x * 0.3), thick);
	float foam = shore * smoothstep(0.35, 0.6, foam_n + shore * 0.4) * far_fade;

	ALBEDO = mix(col, foam_color, foam);
	ROUGHNESS = mix(0.05, 0.6, foam);
	SPECULAR = 0.6;
	METALLIC = 0.0;
	ALPHA = clamp(mix(0.0, 0.93, 1.0 - exp(-thick * (1.2 + (1.0 - clarity) * 3.0))) + foam * 0.7, 0.0, 1.0);
	float crack = texture(normal_b, wpos / 7.0).x * 0.6 + texture(normal_a, wpos / 2.3).x * 0.4;
	vec3 icol = mix(ice_color * 0.85, vec3(0.96, 0.98, 1.0), smoothstep(0.35, 0.75, crack));
	ALBEDO = mix(ALBEDO, icol, ice);
	ROUGHNESS = mix(ROUGHNESS, 0.16, ice);
	SPECULAR = mix(SPECULAR, 0.85, ice);
	ALPHA = mix(ALPHA, 0.95, ice);
	ALPHA *= 1.0 - smoothstep(view_limit * 0.55, view_limit, length(VERTEX));     // no sea drawn far away
}
"""

const RIVER_SHADER := """
shader_type spatial;
render_mode cull_disabled, depth_draw_opaque, shadows_disabled, specular_schlick_ggx;

uniform sampler2D normal_a : hint_normal, repeat_enable, filter_linear_mipmap;
uniform sampler2D normal_b : hint_normal, repeat_enable, filter_linear_mipmap;
uniform sampler2D depth_tex : hint_depth_texture, repeat_disable, filter_nearest;
uniform vec3 shallow_color : source_color = vec3(0.1, 0.55, 0.58);
uniform vec3 deep_color : source_color = vec3(0.02, 0.13, 0.27);
uniform vec3 foam_color : source_color = vec3(0.92, 0.96, 1.0);
uniform float clarity = 0.9;
uniform float tm = 0.0;
uniform float ice = 0.0;
uniform vec3 ice_color : source_color = vec3(0.72, 0.87, 0.95);
uniform float flow = 1.0;
uniform float rise = 0.0;
uniform float still = 0.0;

varying float v_steep;
varying float v_vdist;

void vertex() {
	v_steep = COLOR.b;
	vec2 ld = COLOR.rg * 2.0 - 1.0;
	float k = flow - 1.0;
	VERTEX.xz += ld * UV.x * k * 0.35 * COLOR.a * 12.0 * (1.0 - still);
	VERTEX.y += rise;
	vec4 w = MODEL_MATRIX * vec4(VERTEX, 1.0);
	v_vdist = length((VIEW_MATRIX * w).xyz);
}

void fragment() {
	float lat = UV.x;
	float along = UV.y;
	float spd = mix((0.7 + v_steep * 3.4) * flow, 0.04, still);
	vec2 a1 = vec2(lat * 0.5, along * 0.10 - tm * spd * 0.10);
	vec2 a2 = vec2(lat * 0.8 + 0.37, along * 0.17 - tm * spd * 0.17);
	vec2 a3 = vec2(lat * 1.4, along * 0.45 - tm * spd * 0.45);
	vec2 s1 = mix(a1, vec2(lat, along) * 0.05 + vec2(tm * 0.01, tm * 0.007), still);
	vec2 s2 = mix(a2, vec2(lat, along) * 0.11 + vec2(-tm * 0.02, tm * 0.014), still);
	vec3 n1 = texture(normal_a, s1).xyz * 2.0 - 1.0;
	vec3 n2 = texture(normal_b, s2).xyz * 2.0 - 1.0;
	vec3 n3 = texture(normal_a, a3).xyz * 2.0 - 1.0;
	float far_fade = 1.0 - smoothstep(60.0, 500.0, v_vdist);
	vec3 nrm = normalize(vec3((n1.xy * 0.9 + n2.xy * 0.7) * (0.8 + v_steep * 1.4) + n3.xy * 0.3 * far_fade, 1.0));
	nrm = normalize(mix(nrm, vec3(0.0, 0.0, 1.0), ice * 0.85));
	NORMAL_MAP = nrm * 0.5 + 0.5;
	NORMAL_MAP_DEPTH = 1.0;

	float d = texture(depth_tex, SCREEN_UV).x;
	vec3 ndc = vec3(SCREEN_UV * 2.0 - 1.0, d);
	vec4 vp = INV_PROJECTION_MATRIX * vec4(ndc, 1.0);
	vp.xyz /= vp.w;
	float thick = max(-vp.z + VERTEX.z, 0.0);
	if (!FRONT_FACING) {
		thick = 3.0;
	}
	float depth_k = smoothstep(0.0, 9.0, thick);
	vec3 col = mix(shallow_color, deep_color, depth_k * 0.85);

	float streak = texture(normal_b, vec2(lat * 1.7, along * 0.35 - tm * spd * 0.35)).x;
	float edge = mix(smoothstep(1.0, 0.6, abs(lat)), 1.0, still);        // (a still pool has no river banks to fade towards)
	float shore = 1.0 - smoothstep(0.0, 0.5, thick);
	float foam = clamp(v_steep * (0.35 + streak * 1.1) + shore * smoothstep(0.35, 0.65, streak) * 0.8 + (1.0 - edge) * 0.25 * streak, 0.0, 1.0);

	ALBEDO = mix(col, foam_color, foam);
	ROUGHNESS = mix(0.06, 0.55, foam);
	SPECULAR = 0.6;
	METALLIC = 0.0;
	float a = clamp(1.0 - exp(-thick * (1.4 + (1.0 - clarity) * 3.0)), 0.0, 1.0);
	float head = mix(smoothstep(0.0, 14.0, along), 1.0, still);                  // the spring end of a river fades in instead of ending in a hard edge
	ALPHA = clamp((mix(0.0, 0.92, a) + foam * 0.7) * mix(1.0, edge, 0.85) * head, 0.0, 1.0);
	float crack = texture(normal_b, vec2(lat * 1.3, along * 0.14)).x;
	vec3 icol = mix(ice_color * 0.85, vec3(0.96, 0.98, 1.0), smoothstep(0.35, 0.75, crack));
	ALBEDO = mix(ALBEDO, icol, ice);
	ROUGHNESS = mix(ROUGHNESS, 0.16, ice);
	ALPHA = mix(ALPHA, 0.95 * mix(1.0, edge, 0.6) * head, ice);
}
"""

const FALL_SHADER := """
shader_type spatial;
render_mode cull_disabled, shadows_disabled, specular_schlick_ggx;
uniform sampler2D streak : repeat_enable, filter_linear_mipmap;
uniform vec3 tint : source_color = vec3(0.62, 0.8, 0.9);
uniform float tm = 0.0;
uniform float flow = 1.0;
uniform float big = 0.0;
uniform float thick = 0.0;
void vertex() {
	float n = textureLod(streak, vec2(UV.x * 1.7, UV.y * 0.08 - tm * 0.9 * flow), 0.0).r;
	float n2 = textureLod(streak, vec2(UV.x * 3.1 + 0.4, UV.y * 0.05 - tm * 0.6 * flow), 0.0).r;
	VERTEX += NORMAL * ((n - 0.5) * 0.5 + (n2 - 0.5) * 0.3) * thick * (0.5 + big);
}
void fragment() {
	float x = UV.x;
	float y = UV.y;
	float s1 = texture(streak, vec2(x * 0.9, y * 0.045 - tm * 0.55 * flow)).r;
	float s2 = texture(streak, vec2(x * 2.1 + 0.31, y * 0.08 - tm * 0.9 * flow)).r;
	float s3 = texture(streak, vec2(x * 4.3 + 0.7, y * 0.14 - tm * 1.5 * flow)).r;
	float s = s1 * 0.45 + s2 * 0.35 + s3 * 0.3;
	float edge = smoothstep(1.0, 0.45, abs(x));
	float foam = smoothstep(0.42, 0.9, s);
	vec3 base = mix(tint, vec3(1.0), 0.45 + foam * 0.55 + big * 0.15);
	ALBEDO = base;
	EMISSION = base * 0.22;
	ROUGHNESS = 0.35;
	SPECULAR = 0.5;
	ALPHA = clamp((0.72 + s * 0.3 + big * 0.1) * mix(0.25, 1.0, edge), 0.0, 0.96);
}
"""

const FOAM_SHADER := """
shader_type spatial;
render_mode cull_disabled, shadows_disabled, unshaded;
uniform sampler2D streak : repeat_enable, filter_linear_mipmap;
uniform float tm = 0.0;
varying vec2 v_p;
void vertex() { v_p = UV; }
void fragment() {
	float r = length(v_p);
	float n1 = texture(streak, v_p * 0.35 + vec2(tm * 0.05, -tm * 0.08)).r;
	float n2 = texture(streak, v_p * 0.8 - vec2(tm * 0.09, tm * 0.04)).r;
	float f = smoothstep(0.35, 0.8, n1 * 0.6 + n2 * 0.55);
	ALBEDO = vec3(0.95, 0.98, 1.0);
	ALPHA = clamp((1.0 - smoothstep(0.35, 1.0, r)) * (0.25 + f * 0.75), 0.0, 0.9);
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
var _river_mat: ShaderMaterial
var _pond_mat: ShaderMaterial
var _river_nodes := {}                                  # river id -> MeshInstance3D
var _cliff_nodes := {}                                  # river id -> Array of the waterfall sheets and foam pools drawn for it
var _fall_mat: ShaderMaterial
var _foam_mat: ShaderMaterial
var _fall_big_mat: ShaderMaterial
var _cliffs: Array = []                                 # [x, y, z, drop, half width] of the waterfalls near the player (for the mist)
var _pond_nodes := {}                                   # "x,z" -> MeshInstance3D
var _river_timer := 0.0
var _river_pos := Vector3(1e9, 0, 1e9)
var _falls: Array = []                                  # Vector4s (x, y, z, drop) of the waterfalls near the player
var _springs: Array = []                                # Vector3s of the springs near the player
var _mist: Array = []                                   # pooled GPUParticles3D
var _bubbles: Array = []
var _flow := 1.0
var _prev_snow := 0.0
var ice_amount := 0.0                                  # 0 = open water, 1 = solid ice
var _ice_body: StaticBody3D
var _ice_target := 0.0
var _melt := 0.0
## How strongly the rivers are running (1 = normal; more after rain and snowmelt) and how far the water has risen (metres).
var flow_amount := 1.0
var water_rise := 0.0


func _ready() -> void:
	process_physics_priority = 100                      # runs after the player and enemies have moved, so the swimming push is applied on top
	_find_things()
	_make_surface()
	_make_overlay()
	_make_river_materials()
	_make_particles()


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
	var ssz := minf(surface_size, ocean_view_distance * 2.6)
	pm.size = Vector2(ssz, ssz)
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
	_mat.set_shader_parameter("ice_color", ice_color)
	_mat.set_shader_parameter("view_limit", ocean_view_distance)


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


var _water_ver := 0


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
	_update_flow(delta)
	_level = float(terrain.get("water_level")) + water_rise
	_update_ice(delta)

	var cam := get_viewport().get_camera_3d()
	var cp := cam.global_position if cam else (player.global_position if player else Vector3.ZERO)
	# the sheet follows the camera in whole steps, so the ripples (which are tied to the world) never slide
	var snap := 64.0
	_mesh.global_position = Vector3(snappedf(cp.x, snap), _level, snappedf(cp.z, snap))
	if cam != null and cp.y < float(terrain.call("height_at", cp.x, cp.z)) - 0.4:
		_mesh.visible = false                                  # underground (in a cave or a dug tunnel): no water sheet down here

	var wind := 0.0
	var rain := 0.0
	if weather != null and is_instance_valid(weather):
		wind = float(weather.get("wind_speed"))
		rain = float(weather.get("rain_level"))
	_mat.set_shader_parameter("tm", _t)
	_mat.set_shader_parameter("wave", wave_scale * (0.8 + clampf(wind / 14.0, 0.0, 1.5)))
	_mat.set_shader_parameter("rain", clampf(rain, 0.0, 1.0))
	var wv := int(terrain.get("water_version")) if terrain.get("water_version") != null else 0
	if wv != _water_ver:
		_water_ver = wv
		_refresh_rivers(cp)
	_process_rivers(delta, cp)

	# under the surface: a blue-green tint, and denser fog
	var under := false
	var lv := -1e9
	if cam != null:
		lv = float(terrain.call("water_level_at", cp.x, cp.z))
		under = lv > -1e8 and cp.y < lv - 0.02
	player_underwater = under
	_under_amount = move_toward(_under_amount, 1.0 if under else 0.0, delta * 6.0)
	_under.visible = _under_amount > 0.01
	if _under.visible:
		var tc := underwater_tint
		tc.a *= _under_amount
		_under_mat.set_shader_parameter("tint", tc)
		_under_mat.set_shader_parameter("tm", _t)
		_under_mat.set_shader_parameter("depth_k", clampf((lv - cp.y) / 25.0, 0.0, 1.0))


func _update_ice(delta: float) -> void:
	var target := 0.0
	if freezing and weather != null and is_instance_valid(weather):
		var sc = weather.get("snow_cover")
		var snow := clampf(float(sc), 0.0, 1.0) if sc != null else 0.0
		target = smoothstep(freeze_snow_level, minf(freeze_snow_level + 0.2, 1.0), snow) if snow > 0.0 else 0.0
	if freezing and terrain != null and terrain.has_method("cold_at") and player != null and is_instance_valid(player):
		var pp := (player as Node3D).global_position
		target = maxf(target, smoothstep(0.25, 0.7, float(terrain.call("cold_at", pp.x, pp.z))))   # cold regions keep their water frozen
	if force_ice:
		target = 1.0
	ice_amount = move_toward(ice_amount, target, delta / maxf(freeze_seconds, 0.1))
	_mat.set_shader_parameter("ice", ice_amount)
	for m in [_river_mat, _pond_mat]:
		if m != null:
			m.set_shader_parameter("ice", ice_amount)
	if _river_mat != null:
		_river_mat.set_shader_parameter("still", ice_amount)             # a frozen river stops flowing
	# a solid plate at the water level so you can walk on the lakes and the sea
	var solid := ice_walkable and ice_amount > 0.85
	if _ice_body == null:
		_ice_body = StaticBody3D.new()
		_ice_body.top_level = true
		var cs := CollisionShape3D.new()
		var box := BoxShape3D.new()
		box.size = Vector3(500.0, 2.0, 500.0)
		cs.shape = box
		_ice_body.add_child(cs)
		add_child(_ice_body)
	_ice_body.process_mode = Node.PROCESS_MODE_INHERIT if solid else Node.PROCESS_MODE_DISABLED
	_ice_body.visible = solid
	var cam := get_viewport().get_camera_3d()
	if cam != null:
		_ice_body.global_position = Vector3(snappedf(cam.global_position.x, 64.0), _level - 1.02, snappedf(cam.global_position.z, 64.0))


func _process_rivers(delta: float, cp: Vector3) -> void:
	_river_timer -= delta
	if _river_timer <= 0.0 and Vector2(cp.x - _river_pos.x, cp.z - _river_pos.z).length() > 25.0 or _river_timer < -3.0:
		_river_timer = 0.0
		_refresh_rivers(cp)
	if _river_mat != null:
		_river_mat.set_shader_parameter("tm", _t)
		_river_mat.set_shader_parameter("flow", flow_amount)
		_river_mat.set_shader_parameter("rise", water_rise)
		_pond_mat.set_shader_parameter("tm", _t)
		_pond_mat.set_shader_parameter("rise", water_rise)
		for fm in [_fall_mat, _fall_big_mat, _foam_mat]:
			if fm != null:
				fm.set_shader_parameter("tm", _t)
		for fm in [_fall_mat, _fall_big_mat]:
			if fm != null:
				fm.set_shader_parameter("flow", clampf(flow_amount, 0.7, 2.0))


func _physics_process(delta: float) -> void:
	if not swim_enabled or terrain == null or not _on:
		return
	if ice_walkable and ice_amount > 0.85:
		player_swimming = false
		player_diving = false
		if player != null and player.get("in_water") != null:
			player.set("in_water", false)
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
	var wl := float(terrain.call("water_level_at", p.x, p.z))
	if wl < -1e8:
		wl = _level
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
	var lvl: float = terrain.call("water_level_at", p.x, p.z)        # this spot's own water height (a river, a pond, or the lakes and sea)
	if lvl < -1e8:
		return false
	var cur := Vector3.ZERO
	if current_strength > 0.0:
		cur = terrain.call("river_flow_at", p.x, p.z)
	var dims := _body_dims(b)
	var feet := dims.x
	var hgt := dims.y
	var over := lvl - feet                           # how much water is over the feet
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
		flat += Vector2(cur.x, cur.y) * cur.z * current_strength * delta * 2.0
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
			if head_y > lvl - 0.05 and target.y >= -0.1 and (hold_up or target.y > 0.2):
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
	flat += Vector2(cur.x, cur.y) * cur.z * current_strength * delta * 4.0
	var rest_feet := lvl - hgt * 0.7                 # feet hang this far under the surface when floating (head and shoulders stay out)
	var want_vy := clampf((rest_feet - feet) * 2.5, -3.0, 3.0)
	if is_player:
		if InputMap.has_action(swim_up_action) and Input.is_action_pressed(swim_up_action):
			want_vy = dive_speed * 0.8
	# strong enough to hold the body up against gravity, so the head and shoulders really do stay out of the water
	var vy := move_toward(v.y, want_vy, 30.0 * delta)
	b.velocity = Vector3(flat.x, vy, flat.y)
	return true


# -------------------------
# THE WATER CYCLE: rivers, ponds, waterfalls, springs, and rain and snowmelt feeding them
# -------------------------
## Rain, wet soil and melting snow swell the rivers (faster, wider) and raise every water surface a little; dry spells let them drop.
func _update_flow(delta: float) -> void:
	var rain := 0.0
	var sat := 0.0
	var snow := 0.0
	if weather != null and is_instance_valid(weather):
		rain = clampf(float(weather.get("rain_level")), 0.0, 1.0)
		var ss = weather.get("soil_saturation")
		sat = clampf(float(ss), 0.0, 1.0) if ss != null else 0.0
		var sc = weather.get("snow_cover")
		snow = clampf(float(sc), 0.0, 1.0) if sc != null else 0.0
	var melt_now := maxf(_prev_snow - snow, 0.0) / maxf(delta, 0.001)
	_prev_snow = snow
	_melt = lerpf(_melt, melt_now, 1.0 - exp(-delta * 0.5))
	var target := 1.0
	if rain_raises_water:
		target = 0.8 + 0.3 * sat + 0.7 * rain + clampf(_melt * 80.0, 0.0, 0.6)
	_flow = lerpf(_flow, target, 1.0 - exp(-delta / maxf(flow_response, 0.1)))
	flow_amount = _flow
	water_rise = clampf((_flow - 1.0) * 0.5, -0.1, 0.45)
	terrain.set("water_rise", water_rise)


func _make_river_materials() -> void:
	var fn := FastNoiseLite.new()
	fn.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	fn.frequency = 0.03
	fn.fractal_octaves = 3
	var streak_tex := NoiseTexture2D.new()
	streak_tex.noise = fn
	streak_tex.width = 256
	streak_tex.height = 256
	streak_tex.seamless = true
	var fsh := Shader.new()
	fsh.code = FALL_SHADER
	_fall_mat = ShaderMaterial.new()
	_fall_mat.shader = fsh
	_fall_mat.set_shader_parameter("streak", streak_tex)
	_fall_big_mat = _fall_mat.duplicate() as ShaderMaterial
	_fall_big_mat.set_shader_parameter("big", 1.0)
	_fall_mat.set_shader_parameter("thick", waterfall_fullness)
	_fall_big_mat.set_shader_parameter("thick", waterfall_fullness)
	var fo := Shader.new()
	fo.code = FOAM_SHADER
	_foam_mat = ShaderMaterial.new()
	_foam_mat.shader = fo
	_foam_mat.set_shader_parameter("streak", streak_tex)
	var sh := Shader.new()
	sh.code = RIVER_SHADER
	_river_mat = ShaderMaterial.new()
	_river_mat.shader = sh
	_pond_mat = _river_mat.duplicate() as ShaderMaterial
	_pond_mat.set_shader_parameter("still", 1.0)
	for m in [_river_mat, _pond_mat]:
		m.set_shader_parameter("normal_a", _noise_a)
		m.set_shader_parameter("normal_b", _noise_b)
		m.set_shader_parameter("shallow_color", shallow_color)
		m.set_shader_parameter("deep_color", deep_color)
		m.set_shader_parameter("foam_color", foam_color)
		m.set_shader_parameter("clarity", clarity)
		m.set_shader_parameter("ice_color", ice_color)


func _make_particles() -> void:
	var g := Gradient.new()
	g.colors = PackedColorArray([Color(1, 1, 1, 1), Color(1, 1, 1, 0)])
	var gt := GradientTexture2D.new()
	gt.gradient = g
	gt.fill = GradientTexture2D.FILL_RADIAL
	gt.fill_from = Vector2(0.5, 0.5)
	gt.fill_to = Vector2(1.0, 0.5)
	gt.width = 64
	gt.height = 64
	var qm := QuadMesh.new()
	qm.size = Vector2(1.6, 1.6)
	var qmat := StandardMaterial3D.new()
	qmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	qmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	qmat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	qmat.albedo_texture = gt
	qmat.vertex_color_use_as_albedo = true
	qmat.albedo_color = Color(1, 1, 1, 0.5)
	qmat.cull_mode = BaseMaterial3D.CULL_DISABLED
	qm.material = qmat
	var ramp := Gradient.new()
	ramp.colors = PackedColorArray([Color(1, 1, 1, 0.0), Color(1, 1, 1, 0.55), Color(1, 1, 1, 0.0)])
	ramp.offsets = PackedFloat32Array([0.0, 0.25, 1.0])
	var rt := GradientTexture1D.new()
	rt.gradient = ramp
	for i in 6:
		var p := GPUParticles3D.new()
		p.top_level = true
		p.amount = 36
		p.lifetime = 1.8
		p.local_coords = false
		p.visibility_aabb = AABB(Vector3(-30, -30, -30), Vector3(60, 60, 60))
		var pm := ParticleProcessMaterial.new()
		pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
		pm.emission_box_extents = Vector3(2.0, 0.2, 2.0)
		pm.direction = Vector3(0, 1, 0)
		pm.spread = 22.0
		pm.initial_velocity_min = 1.0
		pm.initial_velocity_max = 3.2
		pm.gravity = Vector3(0, -0.4, 0)
		pm.scale_min = 0.6
		pm.scale_max = 1.8
		pm.color_ramp = rt
		p.process_material = pm
		p.draw_pass_1 = qm
		p.emitting = false
		p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(p)
		_mist.append(p)
	var bq := QuadMesh.new()
	bq.size = Vector2(0.16, 0.16)
	bq.material = qmat
	for i in 2:
		var b := GPUParticles3D.new()
		b.top_level = true
		b.amount = 16
		b.lifetime = 1.2
		b.local_coords = false
		b.visibility_aabb = AABB(Vector3(-10, -10, -10), Vector3(20, 20, 20))
		var bm := ParticleProcessMaterial.new()
		bm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
		bm.emission_sphere_radius = 0.9
		bm.direction = Vector3(0, 1, 0)
		bm.spread = 25.0
		bm.initial_velocity_min = 0.5
		bm.initial_velocity_max = 1.3
		bm.gravity = Vector3(0, -2.2, 0)
		bm.color_ramp = rt
		b.process_material = bm
		b.draw_pass_1 = bq
		b.emitting = false
		b.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(b)
		_bubbles.append(b)


## Draws the rivers and ponds near the player (building their water ribbons once and dropping them again when far away).
func _refresh_rivers(cp: Vector3) -> void:
	_river_pos = cp
	var res: Array = terrain.call("rivers_near", cp.x, cp.z, river_view_distance)
	var rs: Array = res[0]
	var ps: Array = res[1]
	var keep := {}
	_falls.clear()
	_cliffs.clear()
	_springs.clear()
	for rv in rs:
		var id: int = rv["id"]
		keep[id] = true
		if not _river_nodes.has(id):
			var mi := MeshInstance3D.new()
			mi.mesh = _ribbon_mesh(rv)
			mi.material_override = _river_mat
			mi.top_level = true
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			add_child(mi)
			_river_nodes[id] = mi
			var cl: Array = []
			for c in rv["cliffs"]:
				cl.append_array(_make_cliff_nodes(c))
			_cliff_nodes[id] = cl
		for c in rv["cliffs"]:
			if Vector2(float(c[0]) - cp.x, float(c[2]) - cp.z).length() < 170.0:
				_cliffs.append([float(c[3]), float(c[4]), float(c[5]), float(c[7]), float(c[6])])
		for f in rv["falls"]:
			var fv: Vector4 = f
			if Vector2(fv.x - cp.x, fv.z - cp.z).length() < 160.0:
				_falls.append(fv)
	for id in _river_nodes.keys():
		if not keep.has(id):
			(_river_nodes[id] as Node).queue_free()
			_river_nodes.erase(id)
			for cn in _cliff_nodes.get(id, []):
				(cn as Node).queue_free()
			_cliff_nodes.erase(id)
	var pkeep := {}
	for pd in ps:
		var key := "%d,%d" % [int(pd["x"]), int(pd["z"])]
		pkeep[key] = true
		if not _pond_nodes.has(key):
			var pi := MeshInstance3D.new()
			pi.mesh = _disc_mesh(pd)
			pi.material_override = _pond_mat
			pi.top_level = true
			pi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			add_child(pi)
			_pond_nodes[key] = pi
			pi.set_meta("lv", float(pd["level"]) - float(pd.get("drain", 0.0)))
		var pn := _pond_nodes[key] as MeshInstance3D
		pn.position.y = (float(pd["level"]) - float(pd.get("drain", 0.0))) - float(pn.get_meta("lv"))       # a drained pond's water sinks
		if int(pd["kind"]) == 1 and Vector2(float(pd["x"]) - cp.x, float(pd["z"]) - cp.z).length() < 90.0:
			_springs.append(Vector3(float(pd["x"]), float(pd["level"]), float(pd["z"])))
	for key in _pond_nodes.keys():
		if not pkeep.has(key):
			(_pond_nodes[key] as Node).queue_free()
			_pond_nodes.erase(key)
	_place_particles(cp)


func _place_particles(cp: Vector3) -> void:
	_cliffs.sort_custom(func(a: Array, b: Array) -> bool:
		return Vector2(a[0] - cp.x, a[2] - cp.z).length() < Vector2(b[0] - cp.x, b[2] - cp.z).length())
	# big falls get two clouds of mist (one low in the spray, one drifting up the face), small falls one
	var slot := 0
	for c in _cliffs:
		if slot >= _mist.size():
			break
		var drop: float = c[3]
		var hw: float = c[4]
		var wide := hw * 0.75 + 0.3
		for k in (2 if drop >= 6.0 and slot + 1 < _mist.size() else 1):
			var p := _mist[slot] as GPUParticles3D
			var pm := p.process_material as ParticleProcessMaterial
			var up := 0.0 if k == 0 else clampf(drop * 0.35, 1.5, 6.0)
			p.global_position = Vector3(c[0], c[1] + 0.4 + up + water_rise, c[2])
			pm.emission_box_extents = Vector3(wide, 0.3, wide)
			pm.initial_velocity_max = clampf(1.0 + drop * 0.3, 1.5, 4.0)
			pm.scale_max = clampf(1.4 + drop * 0.18, 1.8, 4.5)
			p.amount = 36
			p.emitting = waterfall_mist
			slot += 1
	for i in range(slot, _mist.size()):
		(_mist[i] as GPUParticles3D).emitting = false
	_springs.sort_custom(func(a: Vector3, b: Vector3) -> bool:
		return Vector2(a.x - cp.x, a.z - cp.z).length() < Vector2(b.x - cp.x, b.z - cp.z).length())
	for i in _bubbles.size():
		var b := _bubbles[i] as GPUParticles3D
		if waterfall_mist and i < _springs.size():
			var sp: Vector3 = _springs[i]
			b.global_position = Vector3(sp.x, sp.y + 0.1 + water_rise, sp.z)
			b.emitting = true
		else:
			b.emitting = false


## A strip of water along a river: two vertices per point on the path. COLOR carries the sideways direction (r, g), how steep the
## river is there (b, so waterfalls turn white and fast) and the width (a), which the shader uses to swell the river after rain.
func _ribbon_mesh(rv: Dictionary) -> ArrayMesh:
	var xs: PackedFloat32Array = rv["x"]
	var zs: PackedFloat32Array = rv["z"]
	var ys: PackedFloat32Array = rv["surf"]
	var hws: PackedFloat32Array = rv["hw"]
	var sts: PackedFloat32Array = rv["steep"]
	var n := xs.size()
	var skip := {}
	for c in rv["cliffs"]:
		skip[int(c[8])] = true                          # the waterfall sheet is drawn separately
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var uvs := PackedVector2Array()
	var cols := PackedColorArray()
	var idx := PackedInt32Array()
	var dist := 0.0
	const NC := 7                                           # columns across the river
	var fill := river_fullness
	for i in n:
		var p := Vector2(xs[i], zs[i])
		var tan := Vector2.ZERO
		if i > 0:
			tan += p - Vector2(xs[i - 1], zs[i - 1])
		if i < n - 1:
			tan += Vector2(xs[i + 1], zs[i + 1]) - p
		tan = tan.normalized()
		var nr := Vector2(-tan.y, tan.x)
		var w: float = hws[i] + 1.6 + 0.9 * fill
		var dy := 0.0
		if i < n - 1:
			dy = (ys[i + 1] - ys[i]) / maxf(Vector2(xs[i + 1] - xs[i], zs[i + 1] - zs[i]).length(), 0.1)
		var nrm := Vector3(-dy * tan.x, 1.0, -dy * tan.y).normalized()
		var col := Color(nr.x * 0.5 + 0.5, nr.y * 0.5 + 0.5, sts[i], clampf(float(hws[i]) / 12.0, 0.0, 1.0))
		var crown := minf(0.1 + float(hws[i]) * 0.05, 0.45) * fill            # the middle stands a little proud, like moving water
		for k in NC:
			var u := lerpf(-1.0, 1.0, float(k) / float(NC - 1))
			var yy := ys[i] + 0.12 * fill + crown * (1.0 - u * u)
			verts.append(Vector3(p.x + nr.x * w * u, yy, p.y + nr.y * w * u))
			norms.append(nrm)
			uvs.append(Vector2(u, dist))
			cols.append(col)
		if i < n - 1:
			dist += Vector2(xs[i + 1] - xs[i], zs[i + 1] - zs[i]).length()
			var hy: float = float(terrain.call("height_at", xs[i], zs[i]))
			var hy2: float = float(terrain.call("height_at", xs[i + 1], zs[i + 1]))
			var floating: bool = ys[i] - hy > floating_gap and ys[i + 1] - hy2 > floating_gap       # water over thin air: drop it
			if not skip.has(i) and not floating:
				for k in NC - 1:
					var a2 := i * NC + k
					var b2 := (i + 1) * NC + k
					idx.append_array(PackedInt32Array([a2, a2 + 1, b2, a2 + 1, b2 + 1, b2]))
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_NORMAL] = norms
	arr[Mesh.ARRAY_TEX_UV] = uvs
	arr[Mesh.ARRAY_COLOR] = cols
	arr[Mesh.ARRAY_INDEX] = idx
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return m


## A round pool of still water (a river's pond, or a spring's pool).
func _disc_mesh(pd: Dictionary) -> ArrayMesh:
	var cx: float = pd["x"]
	var cz: float = pd["z"]
	var y: float = pd["level"]
	var r: float = float(pd["r"]) + 2.0                    # fills right up to the bank
	var seg := 28
	if y - float(terrain.call("height_at", cx, cz)) > floating_gap:
		return ArrayMesh.new()                                 # hanging over air
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var uvs := PackedVector2Array()
	var cols := PackedColorArray()
	var idx := PackedInt32Array()
	verts.append(Vector3(cx, y, cz))
	norms.append(Vector3.UP)
	uvs.append(Vector2(0.0, cz))
	cols.append(Color(0.5, 0.5, 0.0, 0.0))
	for i in seg:
		var a := TAU * float(i) / float(seg)
		var x := cx + cos(a) * r
		var z := cz + sin(a) * r
		verts.append(Vector3(x, y, z))
		norms.append(Vector3.UP)
		uvs.append(Vector2(x, z))
		cols.append(Color(0.5, 0.5, 0.0, 0.0))
		idx.append_array(PackedInt32Array([0, 1 + i, 1 + (i + 1) % seg]))
	uvs[0] = Vector2(cx, cz)
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_NORMAL] = norms
	arr[Mesh.ARRAY_TEX_UV] = uvs
	arr[Mesh.ARRAY_COLOR] = cols
	arr[Mesh.ARRAY_INDEX] = idx
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return m


## One waterfall: a sheet of falling water drawn along the ground face (hugging it on a small fall, leaving it in an arc on a big
## one, so the cliff always stays behind the water), and a pool of foam where it lands. c = [lip x, lip y, lip z, foot x, foot y, foot z, half width, drop, index].
func _make_cliff_nodes(c: Array) -> Array:
	var out: Array = []
	var lip := Vector2(c[0], c[2])
	var foot := Vector2(c[3], c[5])
	var ly: float = c[1]
	var fy: float = c[4]
	var hw: float = float(c[6])
	var drop: float = ly - fy
	if drop < 0.5:
		return out
	var d := (foot - lip)
	if d.length() < 0.05:
		d = Vector2(1, 0)
	d = d.normalized()
	var nr := Vector2(-d.y, d.x)
	# ground height along the line of the fall, a little upstream of the lip to well below the foot
	var s0 := -1.2
	var s1 := (foot - lip).length() + 2.2
	var ss := PackedFloat32Array()
	var gs := PackedFloat32Array()
	var s := s0
	while s <= s1:
		var q := lip + d * s
		ss.append(s)
		gs.append(float(terrain.call("height_at", q.x, q.y)))
		s += 0.25
	var big := drop >= 6.0
	var rows := clampi(int(drop * 2.0), 8, 30)
	var cols_n := 11
	var layers := 1 + int(round(waterfall_fullness * 1.6))
	var fw := 1.0 + 0.22 * waterfall_fullness
	for L in layers:
		var verts := PackedVector3Array()
		var norms := PackedVector3Array()
		var uvs := PackedVector2Array()
		var cols := PackedColorArray()
		var idx := PackedInt32Array()
		var prev_s := 0.0
		for r in rows + 1:
			var t := float(r) / float(rows)
			var y := ly - drop * t
			# where the ground surface is at this height (first place along the line where it has dropped to y)
			var xg := s1
			for i in range(1, ss.size()):
				if gs[i] <= y + 0.12 and ss[i] >= -0.3:
					var g0 := gs[i - 1]
					var g1 := gs[i]
					var f := 0.0 if absf(g0 - g1) < 0.001 else clampf((g0 - y - 0.12) / (g0 - g1), 0.0, 1.0)
					xg = lerpf(ss[i - 1], ss[i], f)
					break
			var gap := 0.28
			if big:
				gap += 0.4 + clampf(sqrt(drop * t) * 0.34, 0.0, 1.5) * smoothstep(0.0, 0.25, t)
			else:
				gap += 0.08
			var sx := maxf(xg, prev_s - 0.05) + gap if r > 0 else 0.0
			var lo := float(L) * (0.3 + 0.12 * waterfall_fullness)                       # each extra layer stands a little further out
			prev_s = sx - gap if r > 0 else 0.0
			var w := (hw + 0.5 + (hw * 0.18 * t if big else 0.0)) * (fw - 0.05 * float(L)) if L < 2 else (hw + 0.5) * fw * 0.8
			var along := drop * t
			for k in cols_n:
				var u := lerpf(-1.0, 1.0, float(k) / float(cols_n - 1))
				var bulge := (1.0 - u * u) * waterfall_fullness * (0.15 + (clampf(sqrt(drop * t) * 0.16, 0.0, 0.9) if big else 0.05))
				var q := lip + d * (sx + lo + bulge) + nr * (u * w)
				verts.append(Vector3(q.x, y + water_rise, q.y))
				norms.append(Vector3(d.x, 0.35, d.y).normalized())
				uvs.append(Vector2(u, along))
				cols.append(Color.WHITE)
			if r > 0:
				for k in cols_n - 1:
					var a := (r - 1) * cols_n + k
					var b := r * cols_n + k
					idx.append_array(PackedInt32Array([a, a + 1, b, a + 1, b + 1, b]))
		var arr := []
		arr.resize(Mesh.ARRAY_MAX)
		arr[Mesh.ARRAY_VERTEX] = verts
		arr[Mesh.ARRAY_NORMAL] = norms
		arr[Mesh.ARRAY_TEX_UV] = uvs
		arr[Mesh.ARRAY_COLOR] = cols
		arr[Mesh.ARRAY_INDEX] = idx
		var m := ArrayMesh.new()
		m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
		var mi := MeshInstance3D.new()
		mi.mesh = m
		mi.material_override = _fall_big_mat if big else _fall_mat
		mi.sorting_offset = float(L) * 0.1
		mi.top_level = true
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(mi)
		out.append(mi)

	# the foam pool where the water lands
	var fr := hw * 1.05 + 0.7 + (drop * 0.03 if big else 0.0)      # the foam stays about as wide as the fall itself
	var fm := ArrayMesh.new()
	var fv := PackedVector3Array()
	var fu := PackedVector2Array()
	var fi := PackedInt32Array()
	fv.append(Vector3(foot.x, fy + 0.07, foot.y))
	fu.append(Vector2.ZERO)
	for i in 24:
		var a2 := TAU * float(i) / 24.0
		var off := Vector2(cos(a2), sin(a2))
		fv.append(Vector3(foot.x + off.x * fr, fy + 0.07, foot.y + off.y * fr))
		fu.append(off * 1.0)
		fi.append_array(PackedInt32Array([0, 1 + i, 1 + (i + 1) % 24]))
	var farr := []
	farr.resize(Mesh.ARRAY_MAX)
	farr[Mesh.ARRAY_VERTEX] = fv
	farr[Mesh.ARRAY_TEX_UV] = fu
	farr[Mesh.ARRAY_INDEX] = fi
	fm.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, farr)
	var fmi := MeshInstance3D.new()
	fmi.mesh = fm
	fmi.material_override = _foam_mat
	fmi.top_level = true
	fmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(fmi)
	out.append(fmi)
	return out
