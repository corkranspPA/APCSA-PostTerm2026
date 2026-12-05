extends Node
## CHARACTER CREATION. Name, colours, height and build, with a turning preview.
## When your character model is ready, drop it into "Character Model" (a scene with the model as its root) and it shows up in the
## preview and is stored in PlayerStats.character["model"] for the game to spawn. Until then a stand-in figure is shown.
@export_group("Text")
@export var heading := "Create your character"
@export var next_text := "Next: Stats"
@export var back_text := "Back"
@export_group("Look")
@export var ui_scale := 0.0                           # 0 = automatic (bigger on large screens); or set your own, e.g. 2.0
@export var background_color := Color(0.06, 0.07, 0.1)
@export var background_image: Texture2D
@export var accent := Color(0.95, 0.62, 0.25)
@export var font: Font
@export_group("Character")
@export var character_model: PackedScene
@export var skin_colors: Array[Color] = [Color(0.96, 0.8, 0.69), Color(0.85, 0.65, 0.5), Color(0.66, 0.46, 0.33), Color(0.45, 0.3, 0.2), Color(0.3, 0.2, 0.14), Color(0.55, 0.75, 0.4)]
@export var hair_colors: Array[Color] = [Color(0.08, 0.06, 0.05), Color(0.25, 0.15, 0.08), Color(0.55, 0.35, 0.15), Color(0.85, 0.7, 0.35), Color(0.7, 0.2, 0.1), Color(0.8, 0.8, 0.82)]
@export var outfit_colors: Array[Color] = [Color(0.25, 0.4, 0.7), Color(0.7, 0.2, 0.2), Color(0.2, 0.55, 0.3), Color(0.5, 0.3, 0.6), Color(0.85, 0.65, 0.2), Color(0.2, 0.2, 0.22)]
@export var height_range := Vector2(0.9, 1.1)
@export var build_range := Vector2(0.85, 1.2)
@export_group("Scenes")
@export_file("*.tscn") var title_scene := "res://title_screen.tscn"
@export_file("*.tscn") var stat_scene := "res://stat_screen.tscn"

var _stats: Node
var _pivot: Node3D
var _figure: Node3D
var _skin_mat: StandardMaterial3D
var _hair_mat: StandardMaterial3D
var _outfit_mat: StandardMaterial3D
var _dragging := false
var _name_edit: LineEdit
var _sliders := {}
var _pickers := {}
var _swatch_btns := {}


var _root: Control


func _ready() -> void:
	_root = Control.new()                                   # works on a Control, a CanvasLayer or a plain Node
	_root.name = "Root"
	add_child(_root)
	GameUI.fit(_root, ui_scale)
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_stats = GameUI.stats(get_tree())
	GameUI.background(_root, background_color, background_image)
	var row := HBoxContainer.new()
	row.set_anchors_preset(Control.PRESET_FULL_RECT)
	row.offset_left = 60
	row.offset_right = -60
	row.offset_top = 24
	row.offset_bottom = -24
	row.add_theme_constant_override("separation", 40)
	_root.add_child(row)
	# ---- left: options
	var left := VBoxContainer.new()
	left.custom_minimum_size = Vector2(440, 0)
	left.add_theme_constant_override("separation", 8)
	row.add_child(left)
	left.add_child(GameUI.label(heading, 34, Color.WHITE, font))
	left.add_child(GameUI.label("Name", 18, Color(1, 1, 1, 0.6), font))
	_name_edit = LineEdit.new()
	_name_edit.text = str(_stats.character["name"])
	_name_edit.max_length = 20
	_name_edit.add_theme_font_size_override("font_size", 22)
	_name_edit.text_changed.connect(func(t): _stats.character["name"] = t)
	left.add_child(_name_edit)
	_swatches(left, "Skin", skin_colors, "skin")
	_swatches(left, "Hair", hair_colors, "hair")
	_swatches(left, "Outfit", outfit_colors, "outfit")
	_slider(left, "Height", height_range, "height")
	_slider(left, "Build", build_range, "build")
	var rnd := GameUI.button("Randomize", accent, font, 18)
	rnd.custom_minimum_size = Vector2(160, 40)
	rnd.pressed.connect(_randomize)
	left.add_child(rnd)
	left.add_child(Control.new())
	(left.get_child(-1) as Control).size_flags_vertical = Control.SIZE_EXPAND_FILL
	var nav := HBoxContainer.new()
	nav.add_theme_constant_override("separation", 14)
	left.add_child(nav)
	var back := GameUI.button(back_text, accent, font)
	back.custom_minimum_size = Vector2(140, 52)
	back.pressed.connect(func(): get_tree().change_scene_to_file(title_scene))
	nav.add_child(back)
	var nxt := GameUI.button(next_text, accent, font)
	nxt.pressed.connect(_next)
	nav.add_child(nxt)
	# ---- right: the preview
	var svc := SubViewportContainer.new()
	svc.stretch = true
	svc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	svc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	svc.gui_input.connect(_preview_input)
	row.add_child(svc)
	var vp := SubViewport.new()
	vp.transparent_bg = true
	vp.msaa_3d = Viewport.MSAA_4X
	svc.add_child(vp)
	var cam := Camera3D.new()
	cam.position = Vector3(0, 1.0, 5.6)
	cam.fov = 38
	vp.add_child(cam)
	var key := DirectionalLight3D.new()
	key.rotation_degrees = Vector3(-35, 35, 0)
	key.light_energy = 1.3
	vp.add_child(key)
	var rim := DirectionalLight3D.new()
	rim.rotation_degrees = Vector3(-20, 200, 0)
	rim.light_color = accent
	rim.light_energy = 0.8
	vp.add_child(rim)
	var env := WorldEnvironment.new()
	env.environment = Environment.new()
	env.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.environment.ambient_light_color = Color(0.4, 0.42, 0.5)
	vp.add_child(env)
	_pivot = Node3D.new()
	vp.add_child(_pivot)
	_build_figure()
	_refresh()


func _swatches(parent: Control, title: String, cols: Array[Color], key: String) -> void:
	parent.add_child(GameUI.label(title, 18, Color(1, 1, 1, 0.6), font))
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 8)
	parent.add_child(hb)
	for c in cols:
		var b := Button.new()
		b.custom_minimum_size = Vector2(38, 38)
		b.add_theme_stylebox_override("normal", GameUI.style_box(c, 19, Color(1, 1, 1, 0.3), 2))
		b.add_theme_stylebox_override("hover", GameUI.style_box(c.lightened(0.15), 19, Color.WHITE, 3))
		b.add_theme_stylebox_override("pressed", GameUI.style_box(c, 19, accent, 4))
		b.set_meta("col", c)
		b.pressed.connect(func():
			_stats.character[key] = c
			_refresh())
		hb.add_child(b)
		if not _swatch_btns.has(key):
			_swatch_btns[key] = []
		_swatch_btns[key].append(b)
	var cp := ColorPickerButton.new()                      # any colour at all
	cp.custom_minimum_size = Vector2(38, 38)
	cp.color = _stats.character[key]
	cp.edit_alpha = false
	cp.color_changed.connect(func(c):
		_stats.character[key] = c
		_refresh())
	hb.add_child(cp)
	_pickers[key] = cp


func _slider(parent: Control, title: String, rng: Vector2, key: String) -> void:
	parent.add_child(GameUI.label(title, 18, Color(1, 1, 1, 0.6), font))
	var s := HSlider.new()
	s.min_value = rng.x
	s.max_value = rng.y
	s.step = 0.01
	s.value = float(_stats.character[key])
	s.custom_minimum_size = Vector2(0, 26)
	s.value_changed.connect(func(v):
		_stats.character[key] = v
		_refresh())
	parent.add_child(s)
	_sliders[key] = s


func _build_figure() -> void:
	if _figure != null:
		_figure.queue_free()
	_skin_mat = StandardMaterial3D.new()
	_hair_mat = StandardMaterial3D.new()
	_outfit_mat = StandardMaterial3D.new()
	if character_model != null:
		_figure = character_model.instantiate() as Node3D
		_stats.character["model"] = character_model.resource_path
	else:
		_figure = _stand_in()
	_pivot.add_child(_figure)


## A simple figure shown until the real model exists.
func _stand_in() -> Node3D:
	var root := Node3D.new()
	var parts := [
		[CapsuleMesh.new(), _outfit_mat, Vector3(0, 0.95, 0), Vector3(0.7, 0.7, 0.45)],        # torso and legs
		[SphereMesh.new(), _skin_mat, Vector3(0, 1.88, 0), Vector3(0.36, 0.4, 0.38)],          # head
		[SphereMesh.new(), _hair_mat, Vector3(0, 1.98, -0.03), Vector3(0.38, 0.3, 0.4)],     # hair
		[CapsuleMesh.new(), _skin_mat, Vector3(-0.5, 1.1, 0), Vector3(0.2, 0.55, 0.2)],      # arms
		[CapsuleMesh.new(), _skin_mat, Vector3(0.5, 1.1, 0), Vector3(0.2, 0.55, 0.2)],
	]
	for p in parts:
		var mi := MeshInstance3D.new()
		mi.mesh = p[0]
		mi.material_override = p[1]
		mi.position = p[2]
		mi.scale = p[3]
		root.add_child(mi)
	return root


func _refresh() -> void:
	var c: Dictionary = _stats.character
	_skin_mat.albedo_color = c["skin"]
	_hair_mat.albedo_color = c["hair"]
	_outfit_mat.albedo_color = c["outfit"]
	for key in _pickers:                                    # keep the controls in step (randomize, load, ...)
		(_pickers[key] as ColorPickerButton).color = c[key]
	for key in _sliders:
		(_sliders[key] as HSlider).set_value_no_signal(float(c[key]))
	for key in _swatch_btns:
		for b in _swatch_btns[key]:
			var col: Color = b.get_meta("col")
			var on := col.is_equal_approx(c[key])
			b.add_theme_stylebox_override("normal", GameUI.style_box(col, 19, accent if on else Color(1, 1, 1, 0.3), 5 if on else 2))
	if _figure != null:
		_figure.scale = Vector3(float(c["build"]), float(c["height"]), float(c["build"]))
		# a real model: tint any mesh whose material is named skin / hair / outfit
		for mi in _figure.find_children("*", "MeshInstance3D", true, false):
			for s in (mi as MeshInstance3D).mesh.get_surface_count() if (mi as MeshInstance3D).mesh != null else 0:
				var m := (mi as MeshInstance3D).get_active_material(s)
				if m is StandardMaterial3D:
					var nm := String(m.resource_name).to_lower()
					for key in ["skin", "hair", "outfit"]:
						if nm.contains(key):
							var dup := (m as StandardMaterial3D).duplicate() as StandardMaterial3D
							dup.albedo_color = c[key]
							(mi as MeshInstance3D).set_surface_override_material(s, dup)


func _randomize() -> void:
	var c: Dictionary = _stats.character
	c["skin"] = skin_colors.pick_random()
	c["hair"] = hair_colors.pick_random()
	c["outfit"] = outfit_colors.pick_random()
	c["height"] = randf_range(height_range.x, height_range.y)
	c["build"] = randf_range(build_range.x, build_range.y)
	_refresh()


func _process(delta: float) -> void:
	if _pivot != null and not _dragging:
		_pivot.rotation.y += delta * 0.5


func _preview_input(e: InputEvent) -> void:
	if e is InputEventMouseButton and e.button_index == MOUSE_BUTTON_LEFT:
		_dragging = e.pressed
	elif e is InputEventMouseMotion and _dragging:
		_pivot.rotation.y += e.relative.x * 0.012


func _next() -> void:
	if str(_stats.character["name"]).strip_edges() == "":
		_stats.character["name"] = "Hero"
	get_tree().change_scene_to_file(stat_scene)
