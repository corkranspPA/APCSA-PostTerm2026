extends Node
## STAT DISTRIBUTION. Spend points on movement, damage, health, stamina, shield and mana.
## New game: you start with PlayerStats.start_points (10) to spend however you like, then Begin starts the game.
## In game: the HUD opens this as an overlay (press U) to spend the points you earn from levels. Set mode = LEVEL_UP for that.
enum Mode { NEW_GAME, LEVEL_UP }
@export var mode: Mode = Mode.NEW_GAME
@export_group("Text")
@export var heading_new := "Distribute your starting points"
@export var heading_level := "Level up"
@export var begin_text := "Begin"
@export var done_text := "Done"
@export var back_text := "Back"
@export_group("Look")
@export var ui_scale := 0.0                           # 0 = automatic (bigger on large screens); or set your own, e.g. 2.0
@export var background_color := Color(0.06, 0.07, 0.1)
@export var background_image: Texture2D
@export var accent := Color(0.95, 0.62, 0.25)
@export var font: Font
@export_group("Scenes")
@export_file("*.tscn") var character_scene := "res://character_creation.tscn"
@export_file("*.tscn") var game_scene := "res://main.tscn"        # CHANGE THIS to your game's main scene

var _stats: Node
var _floor := {}                                       # points already locked in (level-up mode)
var _snapshot := {}
var _snap_unspent := 0
var _rows := {}
var _pts_label: Label


var _root: Control


func _ready() -> void:
	_root = Control.new()                                   # works on a Control, a CanvasLayer or a plain Node
	_root.name = "Root"
	add_child(_root)
	GameUI.fit(_root, ui_scale)
	process_mode = Node.PROCESS_MODE_ALWAYS
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_stats = GameUI.stats(get_tree())
	_snapshot = (_stats.points as Dictionary).duplicate()
	_snap_unspent = int(_stats.unspent)
	if mode == Mode.LEVEL_UP:
		_floor = _snapshot.duplicate()
	else:
		for k in _snapshot:
			_floor[k] = 0
	if mode == Mode.NEW_GAME:
		GameUI.background(_root, background_color, background_image)
	else:
		var dim := ColorRect.new()
		dim.color = Color(0, 0, 0, 0.7)
		dim.set_anchors_preset(Control.PRESET_FULL_RECT)
		_root.add_child(dim)
	var panel := PanelContainer.new()
	panel.set_anchors_preset(Control.PRESET_CENTER)
	panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
	panel.grow_vertical = Control.GROW_DIRECTION_BOTH
	panel.custom_minimum_size = Vector2(820, 0)
	panel.add_theme_stylebox_override("panel", GameUI.style_box(Color(0.1, 0.11, 0.15, 0.94), 16, accent.darkened(0.3), 2))
	_root.add_child(panel)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 12)
	panel.add_child(v)
	v.add_child(GameUI.label(heading_new if mode == Mode.NEW_GAME else heading_level, 38, Color.WHITE, font))
	var info := "%s    Level %d" % [str(_stats.character["name"]), int(_stats.level)]
	v.add_child(GameUI.label(info, 18, Color(1, 1, 1, 0.55), font))
	_pts_label = GameUI.label("", 26, accent, font)
	v.add_child(_pts_label)
	for k in _stats.stat_order:
		v.add_child(_make_row(k))
	var nav := HBoxContainer.new()
	nav.add_theme_constant_override("separation", 14)
	v.add_child(nav)
	if mode == Mode.NEW_GAME:
		var back := GameUI.button(back_text, accent, font)
		back.custom_minimum_size = Vector2(140, 52)
		back.pressed.connect(func(): get_tree().change_scene_to_file(character_scene))
		nav.add_child(back)
	var reset := GameUI.button("Reset", accent, font)
	reset.custom_minimum_size = Vector2(140, 52)
	reset.pressed.connect(_reset)
	nav.add_child(reset)
	var go := GameUI.button(begin_text if mode == Mode.NEW_GAME else done_text, accent, font)
	go.pressed.connect(_confirm)
	nav.add_child(go)
	_refresh()


func _make_row(k: String) -> Control:
	var d: Dictionary = _stats.stat_defs[k]
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	var names := VBoxContainer.new()
	names.custom_minimum_size = Vector2(320, 0)
	names.add_child(GameUI.label(str(d["label"]), 22, Color.WHITE, font))
	names.add_child(GameUI.label(str(d["desc"]), 14, Color(1, 1, 1, 0.45), font))
	row.add_child(names)
	var bar := ProgressBar.new()
	bar.custom_minimum_size = Vector2(170, 14)
	bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	bar.show_percentage = false
	bar.max_value = float(_stats.max_points_per_stat)
	var fill := StyleBoxFlat.new()
	fill.bg_color = accent
	var back := StyleBoxFlat.new()
	back.bg_color = Color(1, 1, 1, 0.1)
	bar.add_theme_stylebox_override("fill", fill)
	bar.add_theme_stylebox_override("background", back)
	row.add_child(bar)
	var val := GameUI.label("", 20, Color.WHITE, font)
	val.custom_minimum_size = Vector2(130, 0)
	val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	row.add_child(val)
	var minus := GameUI.button("-", accent, font, 22)
	minus.custom_minimum_size = Vector2(44, 40)
	minus.pressed.connect(func():
		_stats.remove_point(k, int(_floor.get(k, 0)))
		_refresh())
	row.add_child(minus)
	var plus := GameUI.button("+", accent, font, 22)
	plus.custom_minimum_size = Vector2(44, 40)
	plus.pressed.connect(func():
		_stats.add_point(k)
		_refresh())
	row.add_child(plus)
	_rows[k] = {"bar": bar, "val": val, "minus": minus, "plus": plus}
	return row


func _refresh() -> void:
	_pts_label.text = "Points to spend: %d" % int(_stats.unspent)
	for k in _rows:
		var r: Dictionary = _rows[k]
		var p := int(_stats.points.get(k, 0))
		(r["bar"] as ProgressBar).value = p
		var d: Dictionary = _stats.stat_defs[k]
		var cur := float(_stats.get_stat(k))
		(r["val"] as Label).text = "%s%s" % [_fmt(cur), (" " + str(d["unit"])) if str(d["unit"]) != "" else ""]
		(r["minus"] as Button).disabled = p <= int(_floor.get(k, 0))
		(r["plus"] as Button).disabled = not _stats.can_add(k)


func _fmt(v: float) -> String:
	return str(snappedf(v, 0.1)) if absf(v - roundf(v)) > 0.05 else str(int(roundf(v)))


func _reset() -> void:
	_stats.points = _snapshot.duplicate()
	_stats.unspent = _snap_unspent
	_stats.call("_recalc")
	_stats.stats_changed.emit()
	_refresh()


func _confirm() -> void:
	_stats.call("save")
	if mode == Mode.NEW_GAME:
		GameUI.start_game(get_tree(), game_scene, self)
	else:
		_stats.call("apply_to", null)
		get_tree().paused = false
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
		queue_free()
