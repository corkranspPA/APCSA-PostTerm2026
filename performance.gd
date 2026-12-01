extends Node
## PERFORMANCE MANAGER — drop this on any Node in your main scene (or add it as an Autoload). No setup needed.
##
## What it does:
##  * ADAPTIVE RESOLUTION: watches your frame rate and quietly lowers the 3D render resolution when the game starts to lag,
##    then raises it again when there's headroom. The HUD stays sharp (only the 3D world is scaled).
##  * Cheaper shadows: shorter sun-shadow distance, optional softer-shadow quality drop.
##  * Turns off expensive extras that are rarely worth it (MSAA), and turns on occlusion culling + mesh LOD.
##  * Optional frame cap so the GPU isn't running flat out.
##
## Everything is an @export, so you can tweak it in the Inspector.

@export_group("Adaptive resolution")
@export var adaptive_resolution := true
@export var target_fps := 60.0              # the frame rate it tries to hold
@export var min_scale := 0.6                # never render below this fraction of your screen resolution
@export var max_scale := 1.0
@export var adjust_interval := 0.5          # seconds between checks
@export var step_down := 0.06               # how much to lower the scale when lagging
@export var step_up := 0.03                 # how much to raise it when there's headroom (slower, so it doesn't flicker)

@export_group("Rendering")
@export var disable_msaa := true            # MSAA is expensive; FSR upscaling / TAA are cheaper
@export var occlusion_culling := true       # skips drawing things hidden behind hills and walls (needs the Forward+/Mobile renderer)
@export var mesh_lod := true                # distant meshes use simpler versions (only affects meshes that have LODs)
@export var mesh_lod_threshold := 2.0       # higher = switches to simpler meshes sooner (faster)
@export var shadow_distance := 90.0         # how far the sun's shadows reach (0 = leave as is). Shorter = faster
@export var limit_fps := 0                  # 0 = no cap. e.g. 120 to stop the GPU running flat out
@export var show_fps_label := false         # a small FPS counter in the corner (handy while testing)

@export_group("Extra savers")
@export var emergency_savers := true        # if it STILL lags at the lowest resolution, it also trims shadows and screen-space effects, and restores them when things recover
@export var emergency_shadow_distance := 45.0   # shadow reach while in emergency mode
@export var pause_when_unfocused := true    # drops to a low frame rate while the game window is in the background (saves battery and heat)
@export var unfocused_fps := 15
@export var disable_taa := true             # TAA costs GPU time and smears; FSR scaling already smooths edges
@export var shadow_atlas_size := 2048       # point/spot-light shadow atlas (0 = leave as is). 4096 is the default and uses a lot of memory

var _timer := 0.0
var _scale := 1.0
var _smooth_fps := 60.0
var _label: Label
var _can_scale := true
var _bad_time := 0.0
var _good_time := 0.0
var _emergency := false
var _saved_shadow := {}        # DirectionalLight3D -> original shadow distance
var _saved_env := {}           # property name -> original value
var _env: Environment
var _normal_fps_cap := 0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	var vp := get_viewport()
	_can_scale = RenderingServer.get_current_rendering_method() != "gl_compatibility"
	_scale = clampf(vp.scaling_3d_scale, min_scale, max_scale)

	if disable_msaa:
		vp.msaa_3d = Viewport.MSAA_DISABLED
	if occlusion_culling:
		vp.use_occlusion_culling = true
	if mesh_lod:
		vp.mesh_lod_threshold = mesh_lod_threshold
	if limit_fps > 0:
		Engine.max_fps = limit_fps
	_normal_fps_cap = Engine.max_fps
	if disable_taa:
		vp.use_taa = false
	if shadow_atlas_size > 0:
		vp.positional_shadow_atlas_size = shadow_atlas_size
	if shadow_distance > 0.0:
		_apply_shadow_distance.call_deferred()

	if show_fps_label:
		var layer := CanvasLayer.new()
		layer.layer = 100
		_label = Label.new()
		_label.position = Vector2(8, 8)
		layer.add_child(_label)
		add_child(layer)


## Shortens every sun light's shadow reach, which is one of the biggest GPU costs in an open-world scene.
func _apply_shadow_distance() -> void:
	var root := get_tree().current_scene
	if root == null:
		return
	for n in root.find_children("*", "DirectionalLight3D", true, false):
		var l := n as DirectionalLight3D
		if l.shadow_enabled:
			l.directional_shadow_max_distance = minf(l.directional_shadow_max_distance, shadow_distance)


func _notification(what: int) -> void:
	if not pause_when_unfocused:
		return
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		Engine.max_fps = unfocused_fps
	elif what == NOTIFICATION_APPLICATION_FOCUS_IN:
		Engine.max_fps = _normal_fps_cap


## Emergency mode: only used when the resolution is already at its lowest and the game still can't keep up.
func _set_emergency(on: bool) -> void:
	if on == _emergency:
		return
	_emergency = on
	if on:
		if _env == null and get_tree().current_scene != null:
			var we := get_tree().current_scene.find_children("*", "WorldEnvironment", true, false)
			if not we.is_empty():
				_env = (we[0] as WorldEnvironment).environment
		var root := get_tree().current_scene
		if root != null:
			for n in root.find_children("*", "DirectionalLight3D", true, false):
				var l := n as DirectionalLight3D
				if l.shadow_enabled:
					_saved_shadow[l] = l.directional_shadow_max_distance
					l.directional_shadow_max_distance = minf(l.directional_shadow_max_distance, emergency_shadow_distance)
		if _env != null:
			for p in ["ssao_enabled", "ssil_enabled", "ssr_enabled", "sdfgi_enabled"]:
				if p in _env and _env.get(p):
					_saved_env[p] = true
					_env.set(p, false)
	else:
		for l in _saved_shadow:
			if is_instance_valid(l):
				(l as DirectionalLight3D).directional_shadow_max_distance = _saved_shadow[l]
		_saved_shadow.clear()
		if _env != null:
			for p in _saved_env:
				_env.set(p, true)
		_saved_env.clear()


func _process(delta: float) -> void:
	var fps := 1.0 / maxf(delta, 0.0001)
	_smooth_fps = lerpf(_smooth_fps, fps, 0.05)
	if _label:
		_label.text = "%d FPS  (3D scale %d%%)" % [roundi(_smooth_fps), roundi(_scale * 100.0)]

	if not adaptive_resolution or not _can_scale:
		return
	_timer -= delta
	if _timer > 0.0:
		return
	_timer = adjust_interval

	var vp := get_viewport()
	if emergency_savers:
		var step := adjust_interval
		if _smooth_fps < target_fps * 0.85 and _scale <= min_scale + 0.001:
			_bad_time += step
			_good_time = 0.0
		elif _smooth_fps > target_fps * 1.15:
			_good_time += step
			_bad_time = 0.0
		else:
			_bad_time = 0.0
		if not _emergency and _bad_time >= 3.0:
			_set_emergency(true)
		elif _emergency and _good_time >= 6.0:
			_set_emergency(false)
	var new_scale := _scale
	if _smooth_fps < target_fps * 0.92:
		new_scale = maxf(_scale - step_down, min_scale)
	elif _smooth_fps > target_fps * 1.1 and _scale < max_scale:
		new_scale = minf(_scale + step_up, max_scale)
	if is_equal_approx(new_scale, _scale):
		return
	_scale = new_scale
	vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR if _scale >= 0.999 else Viewport.SCALING_3D_MODE_FSR
	vp.scaling_3d_scale = _scale
