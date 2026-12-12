extends CanvasLayer
## HUD for the new systems: mana bar, XP bar, level, and a "points to spend" note. Add it as a child of your game scene.
## Press U (or the action named in open_action, if you make one) to open the level-up stat screen.
@export var open_action := "stat_menu"
@export var open_key: Key = KEY_U
@export var mana_color := Color(0.25, 0.55, 1.0)
@export var xp_color := Color(0.95, 0.8, 0.3)
@export var font: Font
@export var apply_stats_on_start := true                 # copy the chosen stats onto the player (group "player") when the game starts
@export var margin := Vector2(24, 24)
@export var bar_width := 300.0
@export var hud_scale := 1.7                           # makes the bottom-left HUD bigger (1 = the old size)

const SANDBOX := preload("sandbox.gd")
const GRAPHICS := preload("graphics_boost.gd")
const MUSIC := preload("music_player.gd")
@export var sandbox_enabled := true                    # digging, building, inventory and caves (sandbox.gd)
@export var music_enabled := true                       # the game tune (music_player.gd + game_theme.ogg); M mutes it
@export var graphics_boost_enabled := true            # better lighting, shadows, ambient occlusion, bloom and crisper textures (graphics_boost.gd)
var _stats: Node
var _mana_bar: ProgressBar
var _xp_bar: ProgressBar
var _level: Label
var _note: Label
var _mana_txt: Label
var _save_t := 0.0
@export var autosave_seconds := 20.0                   # the world, your position and your stats are saved this often (and when you quit)


func _ready() -> void:
	layer = 20
	GameUI.apply_display(get_tree())
	_stats = GameUI.stats(get_tree())
	var box := VBoxContainer.new()
	box.anchor_top = 1.0
	box.anchor_bottom = 1.0
	box.offset_left = margin.x
	box.offset_bottom = -margin.y
	box.offset_top = -margin.y - 110 * hud_scale
	box.grow_vertical = Control.GROW_DIRECTION_BEGIN
	box.add_theme_constant_override("separation", 6)
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(box)
	_note = GameUI.label("", int(18 * hud_scale), xp_color, font)
	box.add_child(_note)
	_level = GameUI.label("", int(20 * hud_scale), Color.WHITE, font)
	box.add_child(_level)
	_xp_bar = _bar(xp_color, 8.0 * hud_scale)
	box.add_child(_xp_bar)
	var mrow := Control.new()
	mrow.custom_minimum_size = Vector2(bar_width * hud_scale, 22 * hud_scale)
	box.add_child(mrow)
	_mana_bar = _bar(mana_color, 22.0 * hud_scale)
	mrow.add_child(_mana_bar)
	_mana_txt = GameUI.label("", int(15 * hud_scale), Color.WHITE, font)
	_mana_txt.position = Vector2(8 * hud_scale, 0)
	mrow.add_child(_mana_txt)
	_stats.mana_changed.connect(_update)
	_stats.xp_changed.connect(_update)
	_stats.stats_changed.connect(_update)
	_stats.leveled_up.connect(func(l): _note.text = "Level %d! Press U to spend points" % l)
	_update()
	if music_enabled:
		var mu := Node.new()
		mu.set_script(MUSIC)
		add_child(mu)
	if graphics_boost_enabled:
		var gb := Node.new()
		gb.set_script(GRAPHICS)
		add_child(gb)
	if sandbox_enabled:
		var sb := Node.new()
		sb.set_script(SANDBOX)
		add_child(sb)
	if apply_stats_on_start:
		await get_tree().process_frame
		_stats.call("apply_to", null)
		var pl := get_tree().get_first_node_in_group("player") as Node3D
		if pl != null and bool(_stats.get("has_pos")):
			pl.global_position = _stats.get("player_pos") + Vector3(0, 1.0, 0)      # back where you saved


@export var pause_menu_enabled := true                  # Escape opens the pause menu
@export_file("*.tscn") var title_scene := "res://title_screen.tscn"
const PAUSE_MENU := preload("pause_menu.gd")
var _pause_node: Node


func _input(e: InputEvent) -> void:
	if not pause_menu_enabled or not (e is InputEventKey and e.pressed and not e.echo and e.keycode == KEY_ESCAPE):
		return
	if get_tree().paused or (_pause_node != null and is_instance_valid(_pause_node)):
		return                                           # a menu is already open: it handles Escape itself
	get_viewport().set_input_as_handled()
	var layer2 := CanvasLayer.new()
	layer2.layer = 60
	layer2.process_mode = Node.PROCESS_MODE_ALWAYS
	var m := PAUSE_MENU.new() as Node
	m.set("title_scene", title_scene)
	layer2.add_child(m)
	get_tree().root.add_child(layer2)
	m.tree_exited.connect(layer2.queue_free)
	_pause_node = m


func _process(delta: float) -> void:
	if _stats == null:
		return
	_stats.playtime += delta
	_save_t += delta
	if _save_t >= autosave_seconds:
		_save_t = 0.0
		_save()


func _save() -> void:
	if not is_inside_tree():
		return
	var pl := get_tree().get_first_node_in_group("player") as Node3D
	if pl != null:
		_stats.player_pos = pl.global_position
		_stats.has_pos = true
	_stats.call("save")


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST or what == NOTIFICATION_EXIT_TREE:
		if is_inside_tree() and _stats != null and is_instance_valid(_stats):
			_save()


func _bar(col: Color, h: float) -> ProgressBar:
	var b := ProgressBar.new()
	b.custom_minimum_size = Vector2(bar_width * hud_scale, h)
	b.show_percentage = false
	var f := StyleBoxFlat.new()
	f.bg_color = col
	f.set_corner_radius_all(4)
	var bg := StyleBoxFlat.new()
	bg.bg_color = Color(0, 0, 0, 0.55)
	bg.set_corner_radius_all(4)
	b.add_theme_stylebox_override("fill", f)
	b.add_theme_stylebox_override("background", bg)
	return b


func _update() -> void:
	_mana_bar.max_value = _stats.max_mana
	_mana_bar.value = _stats.mana
	_mana_txt.text = "%d / %d" % [int(_stats.mana), int(_stats.max_mana)]
	_xp_bar.max_value = _stats.xp_needed()
	_xp_bar.value = _stats.xp
	_level.text = "%s   Lv %d" % [str(_stats.character["name"]), int(_stats.level)]
	if int(_stats.unspent) > 0:
		if _note.text == "" or not _note.text.begins_with("Level"):
			_note.text = "%d point%s to spend (U)" % [int(_stats.unspent), "" if int(_stats.unspent) == 1 else "s"]
	else:
		_note.text = ""


func _unhandled_input(e: InputEvent) -> void:
	var hit := false
	if InputMap.has_action(open_action):
		hit = e.is_action_pressed(open_action)
	elif e is InputEventKey and e.pressed and not e.echo and e.keycode == open_key:
		hit = true
	if hit and not get_tree().paused:
		var s := load("res://stat_screen.gd").new() as Node
		s.set("mode", 1)
		var layer2 := CanvasLayer.new()
		layer2.layer = 50
		layer2.process_mode = Node.PROCESS_MODE_ALWAYS
		get_tree().root.add_child(layer2)
		layer2.add_child(s)
		s.tree_exited.connect(layer2.queue_free)
		get_tree().paused = true
