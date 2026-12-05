class_name GameUI
extends RefCounted
## Small helpers shared by the title, character and stat screens.

static func stats(tree: SceneTree) -> Node:
	var n := tree.root.get_node_or_null("PlayerStats")
	if n == null:
		n = (load("res://player_stats.gd") as GDScript).new()
		tree.root.add_child(n)
	return n


## Starts the game. Tries the scene you pass, then the one the title screen remembered, then common names (main / game / world / level).
static var auto_loading_screen := true                    # adds the loading screen to the game scene if the scene doesn't have one of its own


static func start_game(tree: SceneTree, path: String, menu: Node = null) -> void:
	if menu != null:                                          # the menu disappears at once, then the (slow) scene load happens
		for c in menu.get_children():
			if c is CanvasItem:
				c.visible = false
		await tree.process_frame
		await tree.process_frame
	var stats := stats(tree)
	var tries: Array = [path, str(stats.get("game_scene"))]
	for n in ["main", "game", "world", "level", "test_world", "main_scene"]:
		tries.append("res://%s.tscn" % n)
	for p in tries:
		if str(p) != "" and ResourceLoader.exists(str(p)):
			tree.paused = false
			tree.change_scene_to_file(str(p))
			if auto_loading_screen:
				await tree.process_frame
				await tree.process_frame
				_ensure_loading_screen(tree)
			return
	if menu != null:
		for c in menu.get_children():
			if c is CanvasItem:
				c.visible = true
	push_error("Could not find your game scene. Set 'game_scene' on the title screen to your world scene (the one with the player).")


## Makes a full-screen menu bigger on large / high-resolution screens. factor 0 = automatic (1.0 at 720p tall, up to 3x), or a number you choose.
static func fit(c: Control, factor := 0.0) -> void:
	c.set_anchors_preset(Control.PRESET_TOP_LEFT)
	var apply := func():
		var vs := c.get_viewport_rect().size
		var s := factor if factor > 0.0 else clampf(vs.y / 720.0, 1.0, 3.0)
		c.scale = Vector2(s, s)
		c.size = vs / s
	apply.call()
	c.get_viewport().size_changed.connect(apply)


static func style_box(col: Color, radius := 10, border := Color(0, 0, 0, 0), bw := 0) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = col
	sb.set_corner_radius_all(radius)
	sb.border_color = border
	sb.set_border_width_all(bw)
	sb.content_margin_left = 18
	sb.content_margin_right = 18
	sb.content_margin_top = 10
	sb.content_margin_bottom = 10
	return sb


static func button(text: String, accent: Color, font: Font = null, size := 22) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(260, 52)
	b.add_theme_font_size_override("font_size", size)
	if font != null:
		b.add_theme_font_override("font", font)
	b.add_theme_stylebox_override("normal", style_box(Color(1, 1, 1, 0.07), 8, Color(1, 1, 1, 0.25), 1))
	b.add_theme_stylebox_override("hover", style_box(accent.darkened(0.15), 8, accent, 2))
	b.add_theme_stylebox_override("pressed", style_box(accent.darkened(0.35), 8, accent, 2))
	b.add_theme_stylebox_override("disabled", style_box(Color(1, 1, 1, 0.03), 8, Color(1, 1, 1, 0.1), 1))
	b.add_theme_color_override("font_hover_color", Color.WHITE)
	b.add_theme_color_override("font_disabled_color", Color(1, 1, 1, 0.3))
	return b


static func label(text: String, size := 20, col := Color.WHITE, font: Font = null) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", col)
	if font != null:
		l.add_theme_font_override("font", font)
	return l


## Full-screen background: an image if given, otherwise a flat colour with a soft vignette.
static func background(parent: Control, color: Color, image: Texture2D) -> void:
	if image != null:
		var tr := TextureRect.new()
		tr.texture = image
		tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
		tr.set_anchors_preset(Control.PRESET_FULL_RECT)
		parent.add_child(tr)
	else:
		var cr := ColorRect.new()
		cr.color = color
		cr.set_anchors_preset(Control.PRESET_FULL_RECT)
		parent.add_child(cr)
	var g := Gradient.new()
	g.colors = PackedColorArray([Color(0, 0, 0, 0), Color(0, 0, 0, 0.6)])
	g.offsets = PackedFloat32Array([0.45, 1.0])
	var gt := GradientTexture2D.new()
	gt.gradient = g
	gt.fill = GradientTexture2D.FILL_RADIAL
	gt.fill_from = Vector2(0.5, 0.5)
	gt.fill_to = Vector2(1.0, 0.5)
	var v := TextureRect.new()
	v.texture = gt
	v.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	v.set_anchors_preset(Control.PRESET_FULL_RECT)
	v.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(v)


static func _ensure_loading_screen(tree: SceneTree) -> void:
	var cs := tree.current_scene
	if cs == null:
		return
	for n in cs.find_children("*", "CanvasLayer", true, false):
		var sc: Script = n.get_script()
		if sc != null and sc.resource_path.get_file() == "loading_screen.gd":
			return
	var path := ""
	for d in [(GameUI as Script).resource_path.get_base_dir(), "res:/"]:
		if ResourceLoader.exists(d + "/loading_screen.gd"):
			path = d + "/loading_screen.gd"
			break
	if path == "":
		return                                                 # no loading_screen.gd in the project: nothing to add
	var ls := CanvasLayer.new()
	ls.set_script(load(path))
	cs.add_child(ls)


## Fullscreen setting: on by default, remembered between runs. Called when the game starts, from the title screen and from the HUD.
static var fullscreen_default := true


static func apply_display(tree: SceneTree) -> void:
	set_fullscreen(is_fullscreen_wanted(), false)


static func is_fullscreen_wanted() -> bool:
	var cf := ConfigFile.new()
	if cf.load("user://display.cfg") == OK:
		return bool(cf.get_value("display", "fullscreen", fullscreen_default))
	return fullscreen_default


static func set_fullscreen(on: bool, save := true) -> void:
	var mode := DisplayServer.WINDOW_MODE_EXCLUSIVE_FULLSCREEN if on else DisplayServer.WINDOW_MODE_WINDOWED
	if DisplayServer.window_get_mode() != mode:
		DisplayServer.window_set_mode(mode)
	if save:
		var cf := ConfigFile.new()
		cf.set_value("display", "fullscreen", on)
		cf.save("user://display.cfg")
