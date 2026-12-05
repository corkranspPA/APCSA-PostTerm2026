extends Node
## ESCAPE MENU. The HUD opens it when you press Escape in the game. Resume, save, volume, fullscreen, back to the title, quit.
@export_group("Text")
@export var heading := "Paused"
@export_group("Look")
@export var ui_scale := 0.0
@export var accent := Color(0.95, 0.62, 0.25)
@export var danger := Color(0.85, 0.25, 0.22)
@export var font: Font
@export_group("Scenes")
@export_file("*.tscn") var title_scene := "res://title_screen.tscn"

var _root: Control
var _stats: Node
var _prev_mouse := Input.MOUSE_MODE_CAPTURED
var _msg: Label


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_stats = GameUI.stats(get_tree())
	_prev_mouse = Input.mouse_mode
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	get_tree().paused = true
	_root = Control.new()
	add_child(_root)
	GameUI.fit(_root, ui_scale)
	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.65)
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	_root.add_child(dim)
	var panel := PanelContainer.new()
	panel.set_anchors_preset(Control.PRESET_CENTER)
	panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
	panel.grow_vertical = Control.GROW_DIRECTION_BOTH
	panel.custom_minimum_size = Vector2(460, 0)
	panel.add_theme_stylebox_override("panel", GameUI.style_box(Color(0.1, 0.11, 0.15, 0.96), 16, accent.darkened(0.3), 2))
	_root.add_child(panel)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 12)
	panel.add_child(v)
	v.add_child(GameUI.label(heading, 40, Color.WHITE, font))
	var resume := GameUI.button("Resume", accent, font)
	resume.pressed.connect(close)
	v.add_child(resume)
	var save := GameUI.button("Save game", accent, font)
	save.pressed.connect(_save)
	v.add_child(save)
	_msg = GameUI.label("", 16, Color(0.6, 0.9, 0.6), font)
	v.add_child(_msg)
	v.add_child(GameUI.label("Volume", 18, Color(1, 1, 1, 0.6), font))
	var vol := HSlider.new()
	vol.min_value = 0.0
	vol.max_value = 1.0
	vol.step = 0.01
	vol.value = db_to_linear(AudioServer.get_bus_volume_db(0))
	vol.custom_minimum_size = Vector2(0, 26)
	vol.value_changed.connect(func(x): AudioServer.set_bus_volume_db(0, linear_to_db(maxf(x, 0.0001))))
	v.add_child(vol)
	var fs := GameUI.button("", accent, font)
	var upd := func(): fs.text = "Fullscreen: %s" % ("On" if GameUI.is_fullscreen_wanted() else "Off")
	upd.call()
	fs.pressed.connect(func():
		GameUI.set_fullscreen(not GameUI.is_fullscreen_wanted())
		upd.call())
	v.add_child(fs)
	var title := GameUI.button("Save and quit to title", accent, font)
	title.pressed.connect(_to_title)
	v.add_child(title)
	var quit := GameUI.button("Quit to desktop", danger, font)
	quit.pressed.connect(func():
		_save()
		get_tree().quit())
	v.add_child(quit)
	resume.grab_focus()


func _unhandled_input(e: InputEvent) -> void:
	if e is InputEventKey and e.pressed and not e.echo and e.keycode == KEY_ESCAPE:
		get_viewport().set_input_as_handled()
		close()


func close() -> void:
	get_tree().paused = false
	Input.mouse_mode = _prev_mouse if _prev_mouse != Input.MOUSE_MODE_VISIBLE else Input.MOUSE_MODE_CAPTURED
	queue_free()


func _save() -> void:
	var pl := get_tree().get_first_node_in_group("player") as Node3D
	if pl != null:
		_stats.player_pos = pl.global_position
		_stats.has_pos = true
	_stats.call("save")
	_msg.text = "Saved."


func _to_title() -> void:
	_save()
	get_tree().paused = false
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	get_tree().change_scene_to_file(title_scene)
	_root.visible = false
	queue_free()                                              # the pause menu goes away with the game scene
