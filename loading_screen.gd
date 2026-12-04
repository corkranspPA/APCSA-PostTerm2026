extends CanvasLayer
## Basic loading screen. Add it as a child of your main scene (any node, it makes its own layer).
## It covers the screen while the terrain around the player is being built, shows a progress bar,
## then fades away. Leave `terrain` empty and it finds the ground node by itself.
@export var terrain: Node
@export var title := "Loading the world"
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
	var bg := ColorRect.new()
	bg.color = background
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	_root.add_child(bg)
	var box := VBoxContainer.new()
	box.set_anchors_preset(Control.PRESET_CENTER)
	box.custom_minimum_size = Vector2(460, 0)
	box.position = Vector2(-230, -60)
	box.add_theme_constant_override("separation", 14)
	_root.add_child(box)
	_label = Label.new()
	_label.text = title
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_label.add_theme_font_size_override("font_size", 30)
	_label.add_theme_color_override("font_color", accent)
	box.add_child(_label)
	_bar = ProgressBar.new()
	_bar.show_percentage = false
	_bar.custom_minimum_size = Vector2(460, 10)
	var fill := StyleBoxFlat.new()
	fill.bg_color = accent
	var back := StyleBoxFlat.new()
	back.bg_color = Color(1, 1, 1, 0.12)
	_bar.add_theme_stylebox_override("fill", fill)
	_bar.add_theme_stylebox_override("background", back)
	_bar.max_value = 1.0
	box.add_child(_bar)
	if tips.size() > 0:
		var tip := Label.new()
		tip.text = tips[randi() % tips.size()]
		tip.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		tip.modulate = Color(1, 1, 1, 0.55)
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
	_label.text = title + ".".repeat(int(_dots * 2.0) % 4)
	if (_t >= min_time and pend == 0 and terrain != null) or _t >= max_time:
		_done = true
		_bar.value = 1.0
		var tw := create_tween()
		tw.tween_property(_root, "modulate:a", 0.0, fade_time)
		tw.tween_callback(queue_free)
