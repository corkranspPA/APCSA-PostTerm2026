extends Node
## GRAPHICS BOOST: turns up the picture quality of the whole scene without touching your scene file.
## Finds your WorldEnvironment and sun (or makes them if there are none) and adds ambient occlusion, soft bloom, filmic colour,
## soft light shafts, sharper shadows, smoother edges and crisper textures at an angle. Every switch below can be turned off.

@export var enabled := true
@export_group("Colour and light")
@export var filmic_tonemap := true
@export_range(0.5, 1.5) var contrast := 1.07
@export_range(0.5, 1.5) var saturation := 1.1
@export var bloom := true
@export_range(0.0, 2.0) var bloom_strength := 0.55
@export var ambient_occlusion := false                 # dark creases where things meet (SSAO). Off for speed
@export_range(0.0, 4.0) var ao_strength := 2.0
@export var bounce_light := false                      # SSIL: light bouncing off the ground (pretty but costly)
@export var light_shafts := false                      # (off for speed) a faint volumetric haze that lets sunbeams show through trees
@export_range(0.0, 0.05) var shaft_density := 0.0025
@export var sky_ambient := true                        # ambient light and reflections come from the sky (when the scene has a sky)
@export_group("Shadows")
@export var sharper_shadows := true
@export var shadow_distance := 170.0
@export var shadow_softness := 1.0                     # how soft shadow edges are
@export var shadow_map_size := 2048
@export_group("Image")
@export var antialiasing := true                       # FXAA on thin leaves and wires (MSAA is off: it is costly)
@export var anisotropic_16x := false                   # ground textures stay sharp at a low angle
@export var debanding := true                          # no stripes in the sky gradient
@export var improve_materials := true                  # every texture in the scene gets sharp filtering at a distance
@export var material_pass_seconds := 30.0              # how often new objects get that treatment

var _t := 0.0
var _done := {}


func _ready() -> void:
	if not enabled:
		return
	await get_tree().process_frame
	await get_tree().process_frame
	_apply()


func _apply() -> void:
	var vp := get_viewport()
	if antialiasing:
		vp.msaa_3d = Viewport.MSAA_DISABLED
		vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA
	if anisotropic_16x:
		vp.anisotropic_filtering_level = Viewport.ANISOTROPY_16X
	vp.use_debanding = debanding
	vp.positional_shadow_atlas_size = shadow_map_size
	RenderingServer.directional_shadow_atlas_set_size(shadow_map_size, true)
	var advanced := RenderingServer.get_current_rendering_method() != "gl_compatibility"      # glow, AO and light shafts need Forward+ or Mobile
	var we := _find_env()
	var env := we.environment
	if filmic_tonemap:
		env.tonemap_mode = Environment.TONE_MAPPER_ACES
		env.tonemap_white = 6.0
	env.adjustment_enabled = true
	env.adjustment_contrast = contrast
	env.adjustment_saturation = saturation
	if bloom and advanced:
		env.glow_enabled = true
		env.glow_intensity = bloom_strength * 0.6
		env.glow_strength = 0.8
		env.glow_bloom = 0.0                                  # only things brighter than the threshold glow (sun glints, fire, lava)
		env.glow_hdr_threshold = 1.5
		env.glow_blend_mode = Environment.GLOW_BLEND_MODE_SCREEN
	if ambient_occlusion and advanced:
		env.ssao_enabled = true
		env.ssao_radius = 1.6
		env.ssao_intensity = ao_strength
		env.ssao_power = 1.6
		env.ssao_detail = 0.6
		env.ssao_light_affect = 0.25
	if bounce_light and advanced:
		env.ssil_enabled = true
		env.ssil_intensity = 0.8
	if sky_ambient and env.sky != null:
		env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
		env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	if light_shafts and advanced and not env.volumetric_fog_enabled:
		env.volumetric_fog_enabled = true
		env.volumetric_fog_density = shaft_density
		env.volumetric_fog_albedo = Color(0.9, 0.93, 1.0)
		env.volumetric_fog_emission = Color(0, 0, 0)
		env.volumetric_fog_anisotropy = 0.72                  # light scatters forward, so beams show when you look toward the sun
		env.volumetric_fog_length = 140.0
		env.volumetric_fog_detail_spread = 2.0
		env.volumetric_fog_ambient_inject = 0.0
	if sharper_shadows:
		for l in get_tree().root.find_children("*", "DirectionalLight3D", true, false):
			var dl := l as DirectionalLight3D
			dl.shadow_enabled = true
			dl.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
			dl.directional_shadow_max_distance = shadow_distance
			dl.directional_shadow_blend_splits = true
			dl.directional_shadow_fade_start = 0.85
			dl.shadow_blur = shadow_softness
			dl.light_angular_distance = 0.4                   # shadows soften the further they fall from what casts them
			dl.shadow_bias = 0.04
			dl.shadow_normal_bias = 1.2
			dl.light_volumetric_fog_energy = 1.0
	_pass_materials()


func _find_env() -> WorldEnvironment:
	for n in get_tree().root.find_children("*", "WorldEnvironment", true, false):
		var w := n as WorldEnvironment
		if w.environment != null:
			return w
	var w2 := WorldEnvironment.new()
	w2.environment = Environment.new()
	w2.environment.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	sky.sky_material = ProceduralSkyMaterial.new()
	w2.environment.sky = sky
	get_tree().current_scene.add_child(w2)
	return w2


func _process(delta: float) -> void:
	if not enabled or not improve_materials:
		return
	_t += delta
	if _t >= material_pass_seconds:
		_t = 0.0
		_pass_materials()


## Gives every textured material crisp filtering with mipmaps and anisotropy, and a touch of rim light on shiny surfaces.
func _pass_materials() -> void:
	if not improve_materials:
		return
	var n := 0
	for m in get_tree().root.find_children("*", "MeshInstance3D", true, false):
		var mi := m as MeshInstance3D
		if mi.mesh == null:
			continue
		for i in mi.mesh.get_surface_count():
			var mat := mi.get_active_material(i)
			if mat is BaseMaterial3D and not _done.has(mat):
				_done[mat] = true
				var bm := mat as BaseMaterial3D
				if bm.albedo_texture != null:
					bm.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
				if bm.normal_enabled == false and bm.albedo_texture != null and bm.roughness > 0.9:
					bm.roughness = 0.88
				n += 1
				if n > 120:
					return                                    # a few at a time, so it never stutters
