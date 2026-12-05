extends Node
## TITLE SCREEN. Make a scene whose root is a Control with this script (title_screen.tscn is included), and set it as your
## project's main scene. Start -> character creation -> stat screen -> the game.
## Everything about the look is an export, so you can restyle it in the Inspector.
@export_group("Text")
@export var title := "TITLE SCREEN"
@export var subtitle := ""
@export var start_text := "New Game"
@export var load_text := "Load Game"
@export var quit_text := "Quit"
@export_group("Look")
@export var ui_scale := 0.0                           # 0 = automatic (bigger on large screens); or set your own, e.g. 2.0
@export var background_color := Color(0.05, 0.06, 0.1)
@export var background_image: Texture2D
@export var logo: Texture2D                             # shown above the title (optional)
@export var accent := Color(0.95, 0.62, 0.25)
@export var title_size := 84
@export var font: Font
@export var music: AudioStream
@export_group("Scenes")
@export_file("*.tscn") var character_scene := "res://character_creation.tscn"
@export_file("*.tscn") var game_scene := "res://main.tscn"       # CHANGE THIS to your game's main scene
@export var show_load := true                            # a Load Game button appears when a saved world exists
@export var show_quit := true


const SAVED_WORLDS := preload("saved_worlds.gd")             # found next to this script, wherever you keep the files
var _root: Control


func _ready() -> void:
	GameUI.apply_display(get_tree())                         # fullscreen from the very first screen
	_root = Control.new()                                   # works on a Control, a CanvasLayer or a plain Node
	_root.name = "Root"
	add_child(_root)
	GameUI.fit(_root, ui_scale)
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	var stats := GameUI.stats(get_tree())
	GameUI.background(_root, background_color, background_image)
	var box := VBoxContainer.new()
	box.set_anchors_preset(Control.PRESET_CENTER)
	box.grow_horizontal = Control.GROW_DIRECTION_BOTH
	box.grow_vertical = Control.GROW_DIRECTION_BOTH
	box.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_theme_constant_override("separation", 16)
	_root.add_child(box)
	if logo != null:
		var lr := TextureRect.new()
		lr.texture = logo
		lr.expand_mode = TextureRect.EXPAND_FIT_HEIGHT_PROPORTIONAL
		lr.custom_minimum_size = Vector2(0, 180)
		lr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		box.add_child(lr)
	var t := GameUI.label(title, title_size, Color.WHITE, font)
	t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	t.add_theme_color_override("font_outline_color", accent.darkened(0.4))
	t.add_theme_constant_override("outline_size", 8)
	box.add_child(t)
	if subtitle != "":
		var st := GameUI.label(subtitle, 22, Color(1, 1, 1, 0.6), font)
		st.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		box.add_child(st)
	box.add_child(Control.new())
	var start := GameUI.button(start_text, accent, font)
	start.pressed.connect(_new_game)
	box.add_child(start)
	if show_load and stats.call("has_saves"):
		var c := GameUI.button(load_text, accent, font)
		c.pressed.connect(_open_load)
		box.add_child(c)
	if show_quit:
		var q := GameUI.button(quit_text, accent, font)
		q.pressed.connect(func(): get_tree().quit())
		box.add_child(q)
	for b in box.get_children():
		if b is Button:
			b.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	if music != null:
		var ap := AudioStreamPlayer.new()
		ap.stream = music
		_root.add_child(ap)
		ap.play()
	start.grab_focus()
	_root.modulate.a = 0.0
	create_tween().tween_property(_root, "modulate:a", 1.0, 0.5)


func _new_game() -> void:
	GameUI.stats(get_tree()).call("reset_new_game")
	GameUI.stats(get_tree()).set("game_scene", game_scene)
	get_tree().change_scene_to_file(character_scene)


func _open_load() -> void:
	_stats_node().set("game_scene", game_scene)
	var n := Node.new()
	n.set_script(SAVED_WORLDS)
	n.set("opened_by_title", true)
	n.set("title_scene", scene_file_path if scene_file_path != "" else "res://title_screen.tscn")
	n.set("game_scene", game_scene)                          # the same game scene you set here
	var t := get_tree()
	t.root.add_child(n)
	t.current_scene = n
	queue_free()


func _stats_node() -> Node:
	return GameUI.stats(get_tree())
