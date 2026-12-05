extends Node
## LOAD GAME: every saved world with its character, level, play time and last-played date. Play loads it; Delete removes it (asks first).
@export_group("Text")
@export var heading := "Load game"
@export var play_text := "Play"
@export var delete_text := "Delete"
@export var back_text := "Back"
@export var empty_text := "No saved worlds yet."
@export_group("Look")
@export var ui_scale := 0.0
@export var background_color := Color(0.06, 0.07, 0.1)
@export var background_image: Texture2D
@export var accent := Color(0.95, 0.62, 0.25)
@export var danger := Color(0.85, 0.25, 0.22)
@export var font: Font
@export_group("Scenes")
@export_file("*.tscn") var title_scene := "res://title_screen.tscn"
@export_file("*.tscn") var game_scene := "res://main.tscn"        # CHANGE THIS to your game's main scene

var opened_by_title := false                            # set by the title screen; anywhere else this node removes itself
var _stats: Node
var _list: VBoxContainer
var _confirm: Control


var _root: Control


func _ready() -> void:
	if not opened_by_title:
		push_warning("saved_worlds.gd is attached to a node in a scene. It only belongs to the title screen's Load Game button, so it removed itself. Remove this script from the node (loading_screen.gd is the one for the loading screen).")
		queue_free()
		return
	_root = Control.new()                                   # works on a Control, a CanvasLayer or a plain Node
	_root.name = "Root"
	add_child(_root)
	GameUI.fit(_root, ui_scale)
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_stats = GameUI.stats(get_tree())
	GameUI.background(_root, background_color, background_image)
	var panel := PanelContainer.new()
	panel.set_anchors_preset(Control.PRESET_CENTER)
	panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
	panel.grow_vertical = Control.GROW_DIRECTION_BOTH
	panel.custom_minimum_size = Vector2(860, 0)
	panel.add_theme_stylebox_override("panel", GameUI.style_box(Color(0.1, 0.11, 0.15, 0.94), 16, accent.darkened(0.3), 2))
	_root.add_child(panel)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 12)
	panel.add_child(v)
	v.add_child(GameUI.label(heading, 38, Color.WHITE, font))
	var sc := ScrollContainer.new()
	sc.custom_minimum_size = Vector2(0, 360)
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	v.add_child(sc)
	_list = VBoxContainer.new()
	_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list.add_theme_constant_override("separation", 10)
	sc.add_child(_list)
	var back := GameUI.button(back_text, accent, font)
	back.custom_minimum_size = Vector2(160, 52)
	back.pressed.connect(func(): get_tree().change_scene_to_file(title_scene))
	v.add_child(back)
	_fill()


func _fill() -> void:
	for c in _list.get_children():
		c.queue_free()
	var saves: Array = _stats.call("list_saves")
	if saves.is_empty():
		_list.add_child(GameUI.label(empty_text, 22, Color(1, 1, 1, 0.5), font))
		return
	for s in saves:
		var row := PanelContainer.new()
		row.add_theme_stylebox_override("panel", GameUI.style_box(Color(1, 1, 1, 0.05), 10, Color(1, 1, 1, 0.12), 1))
		_list.add_child(row)
		var h := HBoxContainer.new()
		h.add_theme_constant_override("separation", 12)
		row.add_child(h)
		var info := VBoxContainer.new()
		info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		info.add_child(GameUI.label(str(s["world_name"]), 24, Color.WHITE, font))
		var when := Time.get_datetime_string_from_unix_time(int(s["last_played"]), true) if int(s["last_played"]) > 0 else "never"
		var mins := int(float(s["playtime"]) / 60.0)
		info.add_child(GameUI.label("%s  -  Level %d  -  %dh %02dm played  -  last played %s" % [s["character_name"], s["level"], mins / 60, mins % 60, when], 15, Color(1, 1, 1, 0.55), font))
		h.add_child(info)
		var play := GameUI.button(play_text, accent, font, 20)
		play.custom_minimum_size = Vector2(130, 48)
		play.pressed.connect(_play.bind(str(s["slot"])))
		h.add_child(play)
		var del := GameUI.button(delete_text, danger, font, 20)
		del.custom_minimum_size = Vector2(130, 48)
		del.pressed.connect(_ask_delete.bind(str(s["slot"]), str(s["world_name"])))
		h.add_child(del)


func _play(slot: String) -> void:
	if _stats.call("load_slot", slot):
		GameUI.start_game(get_tree(), game_scene, self)


func _ask_delete(slot: String, nm: String) -> void:
	if _confirm != null:
		_confirm.queue_free()
	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.7)
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	_root.add_child(dim)
	_confirm = dim
	var p := PanelContainer.new()
	p.set_anchors_preset(Control.PRESET_CENTER)
	p.grow_horizontal = Control.GROW_DIRECTION_BOTH
	p.grow_vertical = Control.GROW_DIRECTION_BOTH
	p.add_theme_stylebox_override("panel", GameUI.style_box(Color(0.12, 0.1, 0.12), 14, danger, 2))
	dim.add_child(p)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 14)
	p.add_child(v)
	v.add_child(GameUI.label("Delete \"%s\"?" % nm, 28, Color.WHITE, font))
	v.add_child(GameUI.label("The world and its character are gone for good.", 18, Color(1, 1, 1, 0.6), font))
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 12)
	v.add_child(hb)
	var no := GameUI.button("Cancel", accent, font, 20)
	no.custom_minimum_size = Vector2(160, 48)
	no.pressed.connect(func():
		dim.queue_free()
		_confirm = null)
	hb.add_child(no)
	var yes := GameUI.button("Delete", danger, font, 20)
	yes.custom_minimum_size = Vector2(160, 48)
	yes.pressed.connect(func():
		_stats.call("delete_slot", slot)
		dim.queue_free()
		_confirm = null
		_fill())
	hb.add_child(yes)
	no.grab_focus()
