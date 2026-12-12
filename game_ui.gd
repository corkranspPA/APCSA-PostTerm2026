class_name GameUI
extends RefCounted
## Small helpers shared by the title, character and stat screens.

static func stats(tree: SceneTree) -> Node:
	var n := tree.root.get_node_or_null("PlayerStats")
	if n == null:
		n = (load("res://player_stats.gd") as GDScript).new()
		tree.root.add_child.call_deferred(n)
	return n


## Starts the game. Tries the scene you pass, then the one the title screen remembered, then common names (main / game / world / level).
static var auto_loading_screen := true                    # adds the loading screen to the game scene if the scene doesn't have one of its own


static func start_game(tree: SceneTree, path: String, menu: Node = null) -> void:
	if auto_loading_screen:
		_show_loading_now(tree)                               # up before anything else, so it is on screen the moment Play is hit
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
			return
	if menu != null:
		for c in menu.get_children():
			if c is CanvasItem:
				c.visible = true
	for n in tree.root.get_children():
		if n.has_meta("play_loading"):
			n.queue_free()
	push_error("Could not find your game scene. Set 'game_scene' on the title screen to your world scene (the one with the player).")


## Makes a full-screen menu bigger on large / high-resolution screens. factor 0 = automatic (1.0 at 720p tall, up to 3x), or a number you choose.
static func fit(c: Control, factor := 0.0) -> void:
	c.set_anchors_preset(Control.PRESET_TOP_LEFT)
	var vp := c.get_viewport()
	var apply := func() -> void:
		if not is_instance_valid(c) or not c.is_inside_tree():
			return                                            # the menu is gone (the game started): nothing to fit
		var vs := c.get_viewport_rect().size
		var s := factor if factor > 0.0 else clampf(vs.y / 720.0, 1.0, 3.0)
		c.scale = Vector2(s, s)
		c.size = vs / s
	apply.call()
	if vp != null:
		vp.size_changed.connect(apply)
		c.tree_exited.connect(func() -> void:
			if is_instance_valid(vp) and vp.size_changed.is_connected(apply):
				vp.size_changed.disconnect(apply))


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


## The loading screen goes on the window root (not the scene), so it survives the scene change and covers the whole wait.
static func _show_loading_now(tree: SceneTree) -> void:
	for n in tree.root.get_children():
		if n.has_meta("play_loading"):
			return
	var ls := _make_loading_layer()
	ls.set_meta("play_loading", true)
	tree.root.add_child(ls)


static func _make_loading_layer() -> CanvasLayer:
	var scr: Script = null
	var found := _find_file("res://", "loading_screen.gd", 0)
	if found != "":
		scr = load(found)
	else:
		var g := GDScript.new()                                   # no loading_screen.gd in the project: use the built-in copy
		g.source_code = LOADING_SRC
		g.reload()
		scr = g
	var ls := CanvasLayer.new()
	ls.set_script(scr)
	ls.process_mode = Node.PROCESS_MODE_ALWAYS
	return ls


static func _find_file(dir: String, file_name: String, depth: int) -> String:
	if depth > 4:
		return ""
	var d := DirAccess.open(dir)
	if d == null:
		return ""
	for f in d.get_files():
		if f == file_name:
			return dir.path_join(f)
	for sub in d.get_directories():
		if sub.begins_with(".") or sub == "addons":
			continue
		var r := _find_file(dir.path_join(sub), file_name, depth + 1)
		if r != "":
			return r
	return ""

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


const LOADING_SRC := """extends CanvasLayer
## Basic loading screen. Add it as a child of your main scene (any node, it makes its own layer).
## It covers the screen while the terrain around the player is being built, shows a progress bar,
## then fades away. Leave `terrain` empty and it finds the ground node by itself.
@export var terrain: Node
@export_group("Text")
@export var title := "Loading the world"
@export var show_tips := true
@export_group("Look")
@export var background_image: Texture2D                 # full-screen picture behind the bar (optional)
@export var logo: Texture2D                             # shown above the title (optional)
@export var font: Font
@export var title_size := 44
@export var bar_size := Vector2(640, 16)
@export var bar_background := Color(1, 1, 1, 0.12)
@export var tip_color := Color(1, 1, 1, 0.55)
@export var custom_scene: PackedScene                   # replace the whole look with your own scene: give it a ProgressBar named "Bar" and a Label named "Title" (both optional)
@export_group("Timing")
@export var min_time := 1.5                        # shown at least this long (seconds)
@export var max_time := 25.0                       # never blocks longer than this
@export var fade_time := 0.6
@export var background := Color(0.05, 0.06, 0.09)
@export var accent := Color(0.95, 0.62, 0.25)
@export var tips: PackedStringArray = [
	"Goblins in packs are tougher than they look.",
	"Fire spreads from tree to tree, and rain puts it out.",
	"Volcano ash means a bomb is on the way.",
	"Rivers run downhill from the snow.",
]

var _root: Control
var _custom_title: Label
var _bar: ProgressBar
var _label: Label
var _t := 0.0
var _peak := 1
var _done := false
var _dots := 0.0


func _ready() -> void:
	layer = 100
	_root = Control.new()
	_root.set_anchors_preset(Control.PRESET_FULL_RECT)
	_root.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_root)
	if custom_scene != null:
		var c := custom_scene.instantiate()
		_root.add_child(c)
		_bar = c.find_child("Bar", true, false) as ProgressBar
		_label = c.find_child("Title", true, false) as Label
		if _bar == null:
			_bar = ProgressBar.new()
		_bar.max_value = 1.0
		return
	if background_image != null:
		var tr := TextureRect.new()
		tr.texture = background_image
		tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
		tr.set_anchors_preset(Control.PRESET_FULL_RECT)
		_root.add_child(tr)
	else:
		var bg := ColorRect.new()
		bg.color = background
		bg.set_anchors_preset(Control.PRESET_FULL_RECT)
		_root.add_child(bg)
	var box := VBoxContainer.new()
	box.set_anchors_preset(Control.PRESET_CENTER)
	var us := clampf(get_viewport().get_visible_rect().size.y / 720.0, 1.0, 3.0)      # bigger on big / high-resolution screens
	box.custom_minimum_size = Vector2(bar_size.x * us, 0)
	box.position = Vector2(-bar_size.x * us * 0.5, -90.0 * us)
	box.add_theme_constant_override("separation", 14)
	_root.add_child(box)
	if logo != null:
		var lr := TextureRect.new()
		lr.texture = logo
		lr.custom_minimum_size = Vector2(0, 220.0 * us)
		lr.expand_mode = TextureRect.EXPAND_FIT_HEIGHT_PROPORTIONAL
		lr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		box.add_child(lr)
	_label = Label.new()
	_label.text = title
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_label.add_theme_font_size_override("font_size", int(title_size * us))
	_label.add_theme_color_override("font_color", accent)
	if font != null:
		_label.add_theme_font_override("font", font)
	box.add_child(_label)
	_bar = ProgressBar.new()
	_bar.show_percentage = false
	_bar.custom_minimum_size = bar_size * us
	var fill := StyleBoxFlat.new()
	fill.bg_color = accent
	var back := StyleBoxFlat.new()
	back.bg_color = bar_background
	_bar.add_theme_stylebox_override("fill", fill)
	_bar.add_theme_stylebox_override("background", back)
	_bar.max_value = 1.0
	box.add_child(_bar)
	if show_tips and tips.size() > 0:
		var tip := Label.new()
		tip.text = tips[randi() % tips.size()]
		tip.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		tip.add_theme_font_size_override("font_size", int(22.0 * us))
		tip.add_theme_color_override("font_color", tip_color)
		if font != null:
			tip.add_theme_font_override("font", font)
		box.add_child(tip)


func _find_terrain() -> Node:
	for n in get_tree().root.find_children("*", "Node3D", true, false):
		if n.has_method("height_at") and n.get("_queue") != null:
			return n
	return null


func _pending() -> int:
	if terrain == null:
		return 0
	var q = terrain.get("_queue")
	var j = terrain.get("_jobs")
	var n := 0
	if q != null:
		n += (q as Array).size()
	if j != null:
		n += (j as Dictionary).size()
	return n


func _process(delta: float) -> void:
	if _done:
		return
	_t += delta
	if terrain == null or not is_instance_valid(terrain):
		terrain = _find_terrain()
	var pend := _pending()
	_peak = maxi(_peak, pend)
	var target := 1.0 - float(pend) / float(_peak)
	if terrain == null:
		target = minf(_t / min_time, 1.0)
	_bar.value = lerpf(_bar.value, maxf(target, minf(_t / max_time, 0.9) * 0.3), minf(delta * 6.0, 1.0))
	_dots += delta
	if _label != null:
		_label.text = title + ".".repeat(int(_dots * 2.0) % 4)
	if (_t >= min_time and pend == 0 and terrain != null) or _t >= max_time:
		_done = true
		_bar.value = 1.0
		var tw := create_tween()
		tw.tween_property(_root, "modulate:a", 0.0, fade_time)
		tw.tween_callback(queue_free)
"""
