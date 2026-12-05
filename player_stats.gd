extends Node
## PLAYER STATS: one place for the character's stats, stat points, experience, levels and mana.
## It is created automatically by the title / character / stat screens (or add it in Project Settings > Autoload as "PlayerStats").
##
## From your own scripts:
##   var ps = get_node("/root/PlayerStats")
##   ps.get_stat("damage")                 -> the final damage number (base value + points)
##   ps.spend_mana(15.0)                   -> true and takes 15 mana, or false if there is not enough (use this instead of ammo)
##   ps.mana / ps.max_mana / ps.ammo       -> current mana (ammo is just another name for it)
##   ps.give_xp(25.0)                      -> enemies call this when they die
##   ps.apply_to(player_node)              -> copies the stats onto your player (see the property names below)
## Signals: stats_changed, xp_changed, leveled_up(level), mana_changed.
signal stats_changed
signal xp_changed
signal leveled_up(level: int)
signal mana_changed

# ---- the stats. "base" = what a character with no points has, "per_point" = what each point adds.
# Put YOUR current values in base so nothing changes for a player who spends no points.
@export var stat_defs := {
	"movement": {"label": "Movement", "base": 9.0, "per_point": 0.45, "unit": "m/s", "desc": "Walk and run speed"},
	"damage":   {"label": "Damage",   "base": 20.0, "per_point": 2.5, "unit": "", "desc": "How hard your attacks hit"},
	"health":   {"label": "Health",   "base": 100.0, "per_point": 12.0, "unit": "", "desc": "Maximum hit points"},
	"stamina":  {"label": "Stamina",  "base": 15.0, "per_point": 1.5, "unit": "", "desc": "Sprinting and dodging"},
	"shield":   {"label": "Shield",   "base": 50.0, "per_point": 8.0, "unit": "", "desc": "Absorbs damage before health"},
	"mana":     {"label": "Mana",     "base": 100.0, "per_point": 12.0, "unit": "", "desc": "Fuels your spells (and replaces ammo)"},
	"efficiency": {"label": "Mana efficiency", "base": 0.0, "per_point": 2.0, "unit": "% off", "desc": "Every attack and spell costs less mana"},
}
@export var stat_order: PackedStringArray = ["health", "stamina", "shield", "mana", "efficiency", "damage", "movement"]
@export var max_cost_reduction := 60.0                   # mana efficiency never makes things more than this % cheaper
@export var start_points := 10                           # points to spend on the stat screen when you begin
@export var points_per_level := 3                        # points earned each level
@export var max_points_per_stat := 30
@export var xp_first_level := 60.0                       # xp needed for level 2; each level needs xp_growth times more
@export var xp_growth := 1.35
@export var mana_regen := 6.0                            # mana per second (when not spending)
@export var mana_regen_delay := 1.0                      # seconds after a spell before it refills
@export var save_dir := "user://saves"                   # every world is one file in here

# ---- names of the properties on YOUR player script that apply_to() fills in (leave "" to skip one)
@export_group("Player property names")
@export var prop_movement := "speed"                   # sprint_speed and crouch_speed are scaled with it automatically
@export var prop_damage := "damage"
@export var prop_health := "max_health"
@export var prop_stamina := "max_stamina"
@export var prop_shield := "max_shield"
@export var prop_mana := "max_mana"

var points := {}                                         # stat name -> points spent
var unspent := 0
var level := 1
var xp := 0.0
var mana := 100.0
var max_mana := 100.0
var character := {                                       # filled in by the character creation screen
	"name": "Hero", "skin": Color(0.85, 0.65, 0.5), "hair": Color(0.25, 0.15, 0.08), "outfit": Color(0.25, 0.4, 0.7),
	"height": 1.0, "build": 1.0, "model": "",
}
var ammo: float:                                         # ammo lines up with the mana bar
	get: return mana
	set(v): mana = clampf(v, 0.0, max_mana); mana_changed.emit()
var _regen_wait := 0.0
# ---- the world this character belongs to
var game_scene := ""                                    # remembered from the title screen
var slot_id := ""                                        # file name of the current save
var world_seed := 0                                      # the terrain seed of this world (ground_chunks uses it)
var world_name := ""
var playtime := 0.0                                      # seconds
var last_played := 0                                     # unix time
var player_pos := Vector3.ZERO                           # where you were when it last saved
var has_pos := false


func _ready() -> void:
	name = "PlayerStats"
	reset_new_game()


func reset_new_game() -> void:
	slot_id = "world_%d_%d" % [int(Time.get_unix_time_from_system()), randi() % 1000]
	world_seed = (randi() % 2000000000) + 1                # a fresh world; the terrain reads this
	world_name = ""
	playtime = 0.0
	has_pos = false
	points.clear()
	for k in stat_defs:
		points[k] = 0
	unspent = start_points
	level = 1
	xp = 0.0
	_recalc()
	mana = max_mana
	stats_changed.emit()
	xp_changed.emit()


func get_stat(stat: String) -> float:
	var d: Dictionary = stat_defs[stat]
	return float(d["base"]) + float(d["per_point"]) * float(points.get(stat, 0))


func preview_stat(stat: String, pts: int) -> float:
	var d: Dictionary = stat_defs[stat]
	return float(d["base"]) + float(d["per_point"]) * float(pts)


func can_add(stat: String) -> bool:
	return unspent > 0 and int(points.get(stat, 0)) < max_points_per_stat


func add_point(stat: String) -> bool:
	if not can_add(stat):
		return false
	points[stat] = int(points[stat]) + 1
	unspent -= 1
	_recalc()
	stats_changed.emit()
	return true


func remove_point(stat: String, floor_points := 0) -> bool:
	if int(points.get(stat, 0)) <= floor_points:
		return false
	points[stat] = int(points[stat]) - 1
	unspent += 1
	_recalc()
	stats_changed.emit()
	return true


func xp_needed(for_level := -1) -> float:
	var l := level if for_level < 0 else for_level
	return xp_first_level * pow(xp_growth, float(l - 1))


func give_xp(amount: float, _source: Node = null) -> void:
	xp += maxf(amount, 0.0)
	while xp >= xp_needed():
		xp -= xp_needed()
		level += 1
		unspent += points_per_level
		leveled_up.emit(level)
		stats_changed.emit()
	xp_changed.emit()


func _recalc() -> void:
	var old := max_mana
	max_mana = get_stat("mana")
	if old > 0.0:
		mana = clampf(mana * max_mana / old, 0.0, max_mana)
	mana_changed.emit()


# ---- mana (and ammo)
## What an attack or spell really costs after your mana efficiency: cost_of(10.0) -> 8.0 with 10 points in it.
func cost_of(cost: float) -> float:
	var cut := clampf(get_stat("efficiency"), 0.0, max_cost_reduction) if stat_defs.has("efficiency") else 0.0
	return cost * (1.0 - cut / 100.0)


func spend_mana(cost: float) -> bool:
	cost = cost_of(cost)
	if mana + 0.0001 < cost:
		return false
	mana -= cost
	_regen_wait = mana_regen_delay
	mana_changed.emit()
	return true


func has_mana(cost: float) -> bool:
	cost = cost_of(cost)
	return mana + 0.0001 >= cost


func _process(delta: float) -> void:
	if mana >= max_mana:
		return
	if _regen_wait > 0.0:
		_regen_wait -= delta
		return
	mana = minf(mana + mana_regen * delta, max_mana)
	mana_changed.emit()


var _orig := {}

## Copies the stats onto your player (player.gd) using the names above. Speed also scales sprint and crouch speed, and damage scales the
## weapon's damage. Call it when the game starts and after leveling (the HUD does both).
func apply_to(player: Node) -> void:
	if player == null:
		player = _find_player()
	if player == null:
		return
	var map := {"movement": prop_movement, "damage": prop_damage, "health": prop_health, "stamina": prop_stamina, "shield": prop_shield, "mana": prop_mana}
	for k in map:
		var pn: String = map[k]
		if pn != "" and pn in player:
			player.set(pn, get_stat(k))
	# movement: keep sprint and crouch in proportion to walking speed
	var mv := get_stat("movement") / float(stat_defs["movement"]["base"])
	for pn in ["sprint_speed", "crouch_speed", "dash_speed", "roll_speed"]:
		if pn in player:
			if not _orig.has(pn):
				_orig[pn] = float(player.get(pn))
			player.set(pn, float(_orig[pn]) * mv)
	# damage: scale whatever damage number the weapon has
	var dm := get_stat("damage") / float(stat_defs["damage"]["base"])
	var targets: Array = [player]
	var wn = player.get("Weapon")
	if wn is Node:
		targets.append(wn)
	for t in targets:
		for pn in ["damage", "bullet_damage", "shot_damage", "base_damage", "hit_damage"]:
			if pn in t:
				var key: String = str(t.get_instance_id()) + pn
				if not _orig.has(key):
					_orig[key] = float(t.get(pn))
				t.set(pn, float(_orig[key]) * dm)
	for extra in ["health", "stamina", "shield"]:            # refill the current bars to the new maximum
		if extra in player and ("max_" + extra) in player:
			player.set(extra, player.get("max_" + extra))


func _find_player() -> Node:
	if not is_inside_tree():
		return null
	var p := get_tree().get_first_node_in_group("player")
	if p != null:
		return p
	for n in get_tree().root.find_children("*", "CharacterBody3D", true, false):
		if "max_stamina" in n and "max_shield" in n:
			return n
	return null


# ---- saving: one file per world in user://saves
func _path(id: String) -> String:
	return "%s/%s.json" % [save_dir, id]


func save() -> void:
	if slot_id == "":
		return
	DirAccess.make_dir_recursive_absolute(save_dir)
	var f := FileAccess.open(_path(slot_id), FileAccess.WRITE)
	if f == null:
		return
	last_played = int(Time.get_unix_time_from_system())
	var ch := character.duplicate()
	for k in ["skin", "hair", "outfit"]:
		ch[k] = (ch[k] as Color).to_html()
	var nm := world_name if world_name != "" else "%s's world" % str(character["name"])
	f.store_string(JSON.stringify({"slot": slot_id, "world_seed": world_seed, "world_name": nm, "playtime": playtime, "last_played": last_played,
		"pos": [player_pos.x, player_pos.y, player_pos.z], "has_pos": has_pos,
		"points": points, "unspent": unspent, "level": level, "xp": xp, "character": ch}))


## Every saved world, newest first: [{slot, world_name, level, character_name, last_played, playtime, world_seed}]
func list_saves() -> Array:
	var out: Array = []
	var d := DirAccess.open(save_dir)
	if d == null:
		return out
	for fn in d.get_files():
		if not fn.ends_with(".json"):
			continue
		var data = JSON.parse_string(FileAccess.get_file_as_string("%s/%s" % [save_dir, fn]))
		if typeof(data) != TYPE_DICTIONARY:
			continue
		out.append({"slot": fn.get_basename(), "world_name": str(data.get("world_name", fn)), "level": int(data.get("level", 1)),
			"character_name": str((data.get("character", {}) as Dictionary).get("name", "Hero")), "last_played": int(data.get("last_played", 0)),
			"playtime": float(data.get("playtime", 0.0)), "world_seed": int(data.get("world_seed", 0))})
	out.sort_custom(func(a, b): return int(a["last_played"]) > int(b["last_played"]))
	return out


func has_saves() -> bool:
	return not list_saves().is_empty()


func delete_slot(id: String) -> void:
	if FileAccess.file_exists(_path(id)):
		DirAccess.remove_absolute(_path(id))
	if id == slot_id:
		slot_id = ""


func load_slot(id: String) -> bool:
	if not FileAccess.file_exists(_path(id)):
		return false
	var data = JSON.parse_string(FileAccess.get_file_as_string(_path(id)))
	if typeof(data) != TYPE_DICTIONARY:
		return false
	slot_id = id
	world_seed = int(data.get("world_seed", 0))
	world_name = str(data.get("world_name", ""))
	playtime = float(data.get("playtime", 0.0))
	last_played = int(data.get("last_played", 0))
	var pa: Array = data.get("pos", [0, 0, 0])
	player_pos = Vector3(float(pa[0]), float(pa[1]), float(pa[2]))
	has_pos = bool(data.get("has_pos", false))
	points.clear()
	for k in stat_defs:
		points[k] = int((data.get("points", {}) as Dictionary).get(k, 0))
	unspent = int(data.get("unspent", 0))
	level = int(data.get("level", 1))
	xp = float(data.get("xp", 0.0))
	var ch: Dictionary = data.get("character", {})
	for k in ch:
		character[k] = Color.html(ch[k]) if k in ["skin", "hair", "outfit"] else ch[k]
	_recalc()
	mana = max_mana
	stats_changed.emit()
	xp_changed.emit()
	return true
