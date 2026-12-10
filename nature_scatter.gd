extends Node3D
## NATURE SCATTER: oak trees, rocks, boulders and fallen logs everywhere around the player.
## Attach it to a plain Node3D. It finds the ground (ground_chunks.gd) and the player by itself.
## Models: rocks.glb (each rock in the file is used as a different rock), log.glb (fallen logs) and oak_tree.glb (its bark picture
## and material are put on the oaks, which are built in code because that file only holds a flat square).
## Everything is placed with a seeded random per square, so the same square always has the same trees and rocks. Squares are built
## when you come near and removed when you go away.

@export var terrain: Node
@export var player: Node3D
@export var rocks_scene: PackedScene                     # leave empty to load res://rocks.glb
@export var log_scene: PackedScene                       # leave empty to load res://log.glb
@export var oak_scene: PackedScene                       # leave empty to load res://oak_tree.glb (only its bark material is used)
@export var world_seed := 0                              # 0 = pick one per run (use ground_chunks' seed_value for a fixed world)

@export_group("Distances")
@export var cell_size := 48.0
@export var tree_distance := 320.0                       # oaks this close are built
@export var rock_distance := 170.0
@export var remove_margin := 60.0
@export var cells_per_tick := 1                          # keeps it smooth: at most this many squares built at once

@export_group("Amounts")
@export var oaks_enabled := true
@export var oak_density := 1.0                           # 1 = normal woods, 0 = none
@export_range(6, 20) var leaf_segments := 12               # leaf clump smoothness (8 = chunky, 16 = round and detailed)
@export var oak_clearings := 0.4                         # how much open ground between the woods (0 = trees everywhere evenly)
@export_group("Oak model")
@export var oak_use_sakura_model := true                # oaks use the same lush textured model as the sakura trees (needs sakura_lod.glb), in green
@export var oak_model_path := "res://sakura_lod.glb"
@export var oak_bark_path := "res://sakura_bark.jpg"
@export var oak_leaf_path := "res://sakura_blossom.png"
@export var oak_model_height := 6.0                     # how tall the model is made at size 1 (metres)
@export var oak_leaf_hue := 0.27                        # 0.33 = pure green, 0.25 = yellow-green
@export var oak_leaf_saturation := 1.35                 # more = richer green
@export_group("")
@export var oak_min_size := 0.85
@export var oak_max_size := 1.6
@export var rocks_enabled := true
@export var rock_density := 1.0
@export var rock_min_size := 1.8
@export var rock_max_size := 5.0
@export var boulder_chance := 0.12                       # per square: a big boulder (several metres)
@export var logs_enabled := true
@export var log_chance := 0.25                           # per square: a fallen log
@export var log_max_triangles := 1500                    # the log model is simplified to about this many triangles
@export var log_size := 5.0                              # the log model is small, this scales it (5 = about 2.3 m long)
@export var spawn_clear_radius := 14.0                   # nothing is placed this close to the world's middle (where you start)
@export var tree_collision := true
@export var rock_collision := true
@export var stone_rocks := true                           # stony ground is covered with real rocks and stones
@export var stone_rock_extra := 40                         # up to this many extra rocks per square on fully stony ground
@export var stone_min_size := 0.6
@export var stone_max_size := 3.0
@export var small_rock_collision_size := 0.9               # rocks bigger than this have collision

var _seed := 0
var _cells := {}                                          # Vector2i -> Node3D
var _timer := 0.0
var _rock_material: StandardMaterial3D = null                # rocks never glow: no emission, rim or shine
var _rock_meshes: Array = []                              # [{mesh, aabb}]
var _log_mesh: Mesh = null
var _log_aabb := AABB()
var _bark: StandardMaterial3D = null
var _leaf: StandardMaterial3D = null
var _oak_variants: Array = []                             # ArrayMesh x 5
var _oak_variants_snow: Array = []                        # the same oaks, white with snow (used where the land is snowy)
var _leaf_snow: StandardMaterial3D
var _bark_snow: StandardMaterial3D
var _trunk_variants: Array = []                           # the same oaks with no leaves, charred (stumps and burnt trunks)
var _charred: StandardMaterial3D
var _trees := {}                                          # cell -> every standing oak there (so fire can find and burn them)
var _rocks := {}                                          # cell -> every rock there (so the pickaxe can find and break them)
var _mined := {}                                          # rocks that have been broken, so they stay gone when the square is rebuilt
var _cur_cell := Vector2i.ZERO
var _cur_rock_n := 0
var _cur_rocks: Array = []
var _burned := {}                                         # oaks that have burned down, so they stay burnt when the square is rebuilt
var _forest: FastNoiseLite
var _rockn: FastNoiseLite


func _ready() -> void:
	call_deferred("_setup")


func _setup() -> void:
	if terrain == null:
		terrain = _find_terrain(get_tree().root)
	if player == null:
		player = get_tree().get_first_node_in_group("player") as Node3D
	_seed = world_seed
	if _seed == 0:
		if terrain != null and terrain.get("seed_value") != null and int(terrain.get("seed_value")) != 0:
			_seed = int(terrain.get("seed_value")) * 7 + 13
		else:
			_seed = randi()
	_forest = FastNoiseLite.new()
	_forest.seed = _seed
	_forest.frequency = 1.0 / 260.0
	_forest.fractal_octaves = 2
	_rockn = FastNoiseLite.new()
	_rockn.seed = _seed + 5
	_rockn.frequency = 1.0 / 180.0
	add_to_group("nature_scatter")
	_load_models()
	_make_oaks()


func _find_terrain(n: Node) -> Node:
	if n.has_method("height_at") and n.has_method("is_wet_at"):
		return n
	for c in n.get_children():
		var r := _find_terrain(c)
		if r != null:
			return r
	return null


# ---------------------------------------------------------------- models
func _find_file(dir_path: String, file_name: String, depth: int) -> String:
	if depth > 6:
		return ""
	var d := DirAccess.open(dir_path)
	if d == null:
		return ""
	for f in d.get_files():
		var n := f.trim_suffix(".import")
		if n.to_lower() == file_name.to_lower():
			return dir_path.path_join(n)
	for sub in d.get_directories():
		if sub.begins_with("."):
			continue
		var r := _find_file(dir_path.path_join(sub), file_name, depth + 1)
		if r != "":
			return r
	return ""


func _pick(slot: PackedScene, file_name: String) -> PackedScene:
	if slot != null:
		return slot
	var p := _find_file("res://", file_name, 0)
	if p == "":
		push_warning("nature_scatter: could not find %s in the project" % file_name)
		return null
	return load(p) as PackedScene


func _load_models() -> void:
	var rs := _pick(rocks_scene, "rocks.glb")
	if rs != null:
		var inst := rs.instantiate()
		for m in inst.find_children("*", "MeshInstance3D", true, false):
			var mi := m as MeshInstance3D
			if mi.mesh != null:
				_rock_meshes.append({"mesh": mi.mesh, "aabb": mi.mesh.get_aabb()})
		inst.free()
		_rock_material = _plain_rock_material()
	var ls := _pick(log_scene, "log.glb")
	if ls != null:
		var inst := ls.instantiate()
		for m in inst.find_children("*", "MeshInstance3D", true, false):
			var mi := m as MeshInstance3D
			if mi.mesh != null:
				_log_mesh = _simplify(mi.mesh, log_max_triangles)
				_log_aabb = mi.mesh.get_aabb()
				break
		inst.free()
	var os := _pick(oak_scene, "oak_tree.glb")
	if os != null:
		var inst := os.instantiate()
		for m in inst.find_children("*", "MeshInstance3D", true, false):
			var mi := m as MeshInstance3D
			var mat := mi.get_active_material(0)
			if mat is StandardMaterial3D:
				_bark = (mat as StandardMaterial3D).duplicate() as StandardMaterial3D
				break
		inst.free()
	if _bark == null:
		_bark = StandardMaterial3D.new()
		_bark.albedo_color = Color(0.32, 0.22, 0.14)
	_bark.uv1_scale = Vector3(1.0, 1.0, 1.0)
	_bark.uv1_offset = Vector3.ZERO
	_bark.uv1_triplanar = false
	_bark.cull_mode = BaseMaterial3D.CULL_DISABLED
	_bark.vertex_color_use_as_albedo = false
	_leaf = StandardMaterial3D.new()
	_leaf.vertex_color_use_as_albedo = true
	_leaf.roughness = 0.9
	_leaf.cull_mode = BaseMaterial3D.CULL_DISABLED
	_leaf.diffuse_mode = BaseMaterial3D.DIFFUSE_BURLEY


# ---------------------------------------------------------------- the oak, built from code
func _make_oaks() -> void:
	if oak_use_sakura_model and _make_model_oaks():
		return
	for v in 5:
		var rng := RandomNumberGenerator.new()
		rng.seed = _seed + 101 * v
		var m := _build_oak(rng)
		_oak_variants.append(m)
		if _charred == null:
			_charred = _bark.duplicate() as StandardMaterial3D
			_charred.albedo_color = Color(0.12, 0.1, 0.09)
		var tm := ArrayMesh.new()
		tm.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, m.surface_get_arrays(0))
		tm.surface_set_material(0, _charred)
		_trunk_variants.append(tm)


## The oaks from the sakura model: its bark and leaf cards, with the pink blossom picture turned into green leaves. Five shapes
## come from the one model by stretching and turning it differently. False (and the code-built oaks are used) if the files are missing.
func _make_model_oaks() -> bool:
	var ps := load(oak_model_path) as PackedScene
	var bark_tex := load(oak_bark_path) as Texture2D
	var leaf_tex := load(oak_leaf_path) as Texture2D
	if ps == null or bark_tex == null or leaf_tex == null:
		return false
	var inst := ps.instantiate()
	var mi := inst.find_child("LOD0", true, false) as MeshInstance3D
	if mi == null or mi.mesh == null or mi.mesh.get_surface_count() < 2:
		inst.free()
		return false
	var src: Mesh = mi.mesh
	inst.free()
	var aabb := src.get_aabb()
	var k := oak_model_height / maxf(aabb.size.y, 0.01)
	var img := leaf_tex.get_image()
	if img == null:
		return false
	if img.is_compressed():
		img.decompress()
	if maxi(img.get_width(), img.get_height()) > 1024:
		img.resize(1024, int(1024.0 * float(img.get_height()) / float(img.get_width())), Image.INTERPOLATE_LANCZOS)
	img.convert(Image.FORMAT_RGBA8)
	for y in img.get_height():
		for x in img.get_width():
			var c := img.get_pixel(x, y)
			if c.a < 0.02:
				continue
			var lum := c.r * 0.3 + c.g * 0.59 + c.b * 0.11
			var hsv_s := clampf(maxf(c.s * oak_leaf_saturation, 0.5), 0.0, 0.85)
			var g := Color.from_hsv(oak_leaf_hue + (lum - 0.6) * 0.07, hsv_s, clampf(lum * 0.78 + 0.1, 0.1, 0.9), c.a)
			img.set_pixel(x, y, g)
	img.generate_mipmaps()
	_bark = StandardMaterial3D.new()
	_bark.albedo_texture = bark_tex
	_bark.albedo_color = Color(0.8, 0.74, 0.7)
	_bark.roughness = 0.95
	_bark.uv1_triplanar = true
	_bark.uv1_scale = Vector3.ONE * 0.5
	_bark.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	_leaf = StandardMaterial3D.new()
	_leaf.albedo_texture = ImageTexture.create_from_image(img)
	_leaf.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
	_leaf.alpha_scissor_threshold = 0.35
	_leaf.cull_mode = BaseMaterial3D.CULL_DISABLED
	_leaf.roughness = 0.85
	_leaf.diffuse_mode = BaseMaterial3D.DIFFUSE_LAMBERT_WRAP
	_leaf.backlight_enabled = true
	_leaf.backlight = Color(0.35, 0.45, 0.2)                    # sunlight glows through the leaves
	_leaf.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	var base := Vector3(-(aabb.position.x + aabb.size.x * 0.5), -aabb.position.y - 0.4 / k, -(aabb.position.z + aabb.size.z * 0.5))
	for v in 5:
		var rng := RandomNumberGenerator.new()
		rng.seed = _seed + 131 * v
		var sx := rng.randf_range(0.9, 1.22)
		var sy := rng.randf_range(0.92, 1.12)
		var tfm := Transform3D(Basis(Vector3.UP, TAU * float(v) / 5.0 + rng.randf() * 0.6).scaled(Vector3(sx, sy, sx * rng.randf_range(0.9, 1.1))) * Basis.from_scale(Vector3.ONE * k), Vector3.ZERO)
		tfm.origin = tfm.basis * base
		var mesh := ArrayMesh.new()
		var w2 := SurfaceTool.new()
		w2.begin(Mesh.PRIMITIVE_TRIANGLES)
		w2.append_from(src, 0, tfm)
		w2.commit(mesh)
		mesh.surface_set_material(0, _bark)
		var l2 := SurfaceTool.new()
		l2.begin(Mesh.PRIMITIVE_TRIANGLES)
		l2.append_from(src, 1, tfm)
		l2.commit(mesh)
		mesh.surface_set_material(1, _leaf)
		_oak_variants.append(mesh)
		if _charred == null:
			_charred = _bark.duplicate() as StandardMaterial3D
			_charred.albedo_color = Color(0.14, 0.12, 0.11)
		var tm := ArrayMesh.new()
		tm.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, mesh.surface_get_arrays(0))
		tm.surface_set_material(0, _charred)
		_trunk_variants.append(tm)
	return true


func _whiten(tex: Texture2D, amount: float) -> ImageTexture:
	var im := tex.get_image()
	if im.is_compressed():
		im.decompress()
	if maxi(im.get_width(), im.get_height()) > 512:
		im.resize(512, int(512.0 * float(im.get_height()) / float(im.get_width())), Image.INTERPOLATE_BILINEAR)
	im.convert(Image.FORMAT_RGBA8)
	for y in im.get_height():
		for x in im.get_width():
			var c := im.get_pixel(x, y)
			im.set_pixel(x, y, Color(lerpf(c.r, 0.93, amount), lerpf(c.g, 0.96, amount), lerpf(c.b, 1.0, amount), c.a))
	im.generate_mipmaps()
	return ImageTexture.create_from_image(im)


## Snow-covered copies of the oaks, made once, for the snowy regions.
func _make_snow_variants() -> void:
	if not _oak_variants_snow.is_empty() or _oak_variants.is_empty():
		return
	_leaf_snow = _leaf.duplicate() as StandardMaterial3D
	_bark_snow = _bark.duplicate() as StandardMaterial3D
	if _leaf.albedo_texture != null:
		_leaf_snow.albedo_texture = _whiten(_leaf.albedo_texture, 0.8)
	_leaf_snow.albedo_color = Color(1, 1, 1)
	_leaf_snow.backlight = Color(0.25, 0.28, 0.32)
	if _bark.albedo_texture != null:
		_bark_snow.albedo_texture = _whiten(_bark.albedo_texture, 0.45)
	else:
		_bark_snow.albedo_color = _bark.albedo_color.lerp(Color.WHITE, 0.5)
	_bark_snow.albedo_color = Color(1, 1, 1)
	for m in _oak_variants:
		var src: ArrayMesh = m
		var nm := ArrayMesh.new()
		for i in src.get_surface_count():
			nm.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, src.surface_get_arrays(i))
			nm.surface_set_material(i, _bark_snow if i == 0 else _leaf_snow)
		_oak_variants_snow.append(nm)


func _ring_pts(c: Vector3, r: float, sides: int, up: Vector3, rot: float) -> Array:
	var a := up.cross(Vector3.RIGHT)
	if a.length() < 0.1:
		a = up.cross(Vector3.FORWARD)
	a = a.normalized()
	var b := up.cross(a).normalized()
	var out: Array = []
	for i in sides:
		var t := TAU * float(i) / float(sides) + rot
		out.append(c + (a * cos(t) + b * sin(t)) * r)
	return out


## A tapered tube along a list of points, with the bark's picture wrapped round it.
func _tube(st: SurfaceTool, pts: Array, radii: Array, sides: int, rng: RandomNumberGenerator, v_scale: float) -> void:
	var rings: Array = []
	var along := 0.0
	var vs: Array = []
	for i in pts.size():
		var up: Vector3
		if i == 0:
			up = (pts[1] - pts[0]).normalized()
		elif i == pts.size() - 1:
			up = (pts[i] - pts[i - 1]).normalized()
		else:
			up = (pts[i + 1] - pts[i - 1]).normalized()
		rings.append(_ring_pts(pts[i], radii[i], sides, up, 0.0))
		if i > 0:
			along += (pts[i] - pts[i - 1]).length()
		vs.append(along * v_scale)
	for i in pts.size() - 1:
		for k in sides:
			var k2 := (k + 1) % sides
			var p00: Vector3 = rings[i][k]
			var p01: Vector3 = rings[i][k2]
			var p10: Vector3 = rings[i + 1][k]
			var p11: Vector3 = rings[i + 1][k2]
			var u0 := float(k) / float(sides) * 2.0
			var u1 := float(k + 1) / float(sides) * 2.0
			var n00: Vector3 = (p00 - (pts[i] as Vector3)).normalized()
			var n01: Vector3 = (p01 - (pts[i] as Vector3)).normalized()
			var n10: Vector3 = (p10 - (pts[i + 1] as Vector3)).normalized()
			var n11: Vector3 = (p11 - (pts[i + 1] as Vector3)).normalized()
			for q in [[p00, n00, u0, vs[i]], [p10, n10, u0, vs[i + 1]], [p01, n01, u1, vs[i]], [p01, n01, u1, vs[i]], [p10, n10, u0, vs[i + 1]], [p11, n11, u1, vs[i + 1]]]:
				st.set_normal(q[1])
				st.set_uv(Vector2(q[2], q[3]))
				st.add_vertex(q[0])


## A lumpy leaf clump: a squashed sphere with jittered corners, darker underneath.
func _blob(st: SurfaceTool, c: Vector3, r: float, rng: RandomNumberGenerator, tint: Color) -> void:
	var seg := leaf_segments
	var rg := maxi(leaf_segments * 5 / 8, 3)
	var grid: Array = []
	var pole_jit := 1.0 + rng.randf_range(-0.12, 0.12)
	for j in rg + 1:
		var row: Array = []
		var phi := PI * float(j) / float(rg)
		for i in seg:
			var th := TAU * float(i) / float(seg)
			var jit := pole_jit if (j == 0 or j == rg) else 1.0 + rng.randf_range(-0.18, 0.18)
			var dirv := Vector3(sin(phi) * cos(th), cos(phi) * 0.78, sin(phi) * sin(th))
			var p := c + dirv * r * jit
			row.append(p)
		grid.append(row)
	for j in rg:
		for i in seg:
			var i2 := (i + 1) % seg
			var a: Vector3 = grid[j][i]
			var b: Vector3 = grid[j][i2]
			var cc: Vector3 = grid[j + 1][i]
			var d: Vector3 = grid[j + 1][i2]
			for tri in [[a, cc, b], [b, cc, d]]:
				var n: Vector3 = ((tri[1] - tri[0]).cross(tri[2] - tri[0])).normalized()
				for p in tri:
					var h := clampf((p.y - (c.y - r)) / (2.0 * r), 0.0, 1.0)
					st.set_color(tint.darkened(0.45 * (1.0 - h)).lightened(0.12 * h))
					st.set_normal((n + (p - c).normalized() * 1.5).normalized())      # round-ish shading on flat faces
					st.add_vertex(p)


func _build_oak(rng: RandomNumberGenerator) -> ArrayMesh:
	var trunk := SurfaceTool.new()
	trunk.begin(Mesh.PRIMITIVE_TRIANGLES)
	var leaves := SurfaceTool.new()
	leaves.begin(Mesh.PRIMITIVE_TRIANGLES)
	var height := rng.randf_range(3.4, 4.6)
	var lean := Vector3(rng.randf_range(-0.25, 0.25), 0.0, rng.randf_range(-0.25, 0.25))
	var pts: Array = []
	var radii: Array = []
	var steps := 8
	for i in steps + 1:
		var t := float(i) / float(steps)
		pts.append(Vector3(0, -0.5 + (height + 0.5) * t, 0) + lean * t * t * 2.0)
		var flare := 1.0 + 0.9 * pow(1.0 - clampf(t * 5.0, 0.0, 1.0), 2.0)
		radii.append(lerpf(0.36, 0.2, t) * flare)
	_tube(trunk, pts, radii, 9, rng, 0.5)
	var top: Vector3 = pts[steps]
	var tint_base := Color(0.2, 0.4, 0.1).lerp(Color(0.34, 0.5, 0.12), rng.randf())
	# main boughs
	var boughs := rng.randi_range(4, 6)
	var ang0 := rng.randf() * TAU
	for b in boughs:
		var a := ang0 + TAU * float(b) / float(boughs) + rng.randf_range(-0.3, 0.3)
		var hb := rng.randf_range(0.55, 0.9)
		var start: Vector3 = pts[int(hb * steps)]
		var dirv := Vector3(cos(a), rng.randf_range(0.5, 0.9), sin(a)).normalized()
		var ln := rng.randf_range(1.5, 2.4)
		var bp: Array = [start - dirv * 0.1, start + dirv * ln * 0.5 + Vector3(0, 0.15, 0), start + dirv * ln]
		_tube(trunk, bp, [0.16, 0.1, 0.05], 5, rng, 0.5)
		var tip: Vector3 = bp[2]
		var tc := tint_base.lerp(Color(0.4, 0.55, 0.15), rng.randf() * 0.5)
		_blob(leaves, tip + Vector3(0, 0.55, 0), rng.randf_range(1.5, 2.3), rng, tc)
		if rng.randf() < 0.6:
			_blob(leaves, tip + dirv * -0.8 + Vector3(0, 1.4, 0), rng.randf_range(1.3, 1.9), rng, tc.lightened(0.05))
	_blob(leaves, top + Vector3(0, 1.4, 0), rng.randf_range(2.0, 2.8), rng, tint_base.lightened(0.06))
	_blob(leaves, top + Vector3(0, 0.4, 0), rng.randf_range(1.8, 2.4), rng, tint_base)
	var mesh := ArrayMesh.new()
	trunk.commit(mesh)
	mesh.surface_set_material(0, _bark)
	leaves.commit(mesh)
	mesh.surface_set_material(1, _leaf)
	return mesh


# ---------------------------------------------------------------- squares
func _process(delta: float) -> void:
	if terrain == null or player == null or _oak_variants.is_empty():
		return
	_timer -= delta
	if _timer > 0.0:
		return
	_timer = 0.2
	var pp := player.global_position
	var far := maxf(tree_distance, rock_distance)
	var c0 := Vector2i(floori((pp.x - far) / cell_size), floori((pp.z - far) / cell_size))
	var c1 := Vector2i(floori((pp.x + far) / cell_size), floori((pp.z + far) / cell_size))
	var todo: Array = []
	for i in range(c0.x, c1.x + 1):
		for j in range(c0.y, c1.y + 1):
			var k := Vector2i(i, j)
			if _cells.has(k):
				continue
			var cx := (float(i) + 0.5) * cell_size
			var cz := (float(j) + 0.5) * cell_size
			var d := Vector2(cx - pp.x, cz - pp.z).length() - cell_size * 0.7
			if d < far:
				todo.append([d, k])
	todo.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
	var built := 0
	for t in todo:
		if built >= cells_per_tick:
			break
		_cells[t[1]] = _build_cell(t[1], pp)
		built += 1
	for k in _cells.keys():
		var cx := (float(k.x) + 0.5) * cell_size
		var cz := (float(k.y) + 0.5) * cell_size
		if Vector2(cx - pp.x, cz - pp.z).length() > far + remove_margin + cell_size:
			(_cells[k] as Node).queue_free()
			_cells.erase(k)
			_trees.erase(k)
			_rocks.erase(k)


func _hash2(a: int, b: int) -> int:
	return hash(Vector3i(_seed, a, b))


func _build_cell(k: Vector2i, pp: Vector3) -> Node3D:
	var root := Node3D.new()
	root.top_level = true
	add_child(root)
	var rng := RandomNumberGenerator.new()
	rng.seed = _hash2(k.x, k.y)
	var x0 := float(k.x) * cell_size
	var z0 := float(k.y) * cell_size
	var cc := Vector2(x0 + cell_size * 0.5, z0 + cell_size * 0.5)
	var near_tree := Vector2(cc.x - pp.x, cc.y - pp.z).length() - cell_size * 0.7 < tree_distance
	var near_rock := Vector2(cc.x - pp.x, cc.y - pp.z).length() - cell_size * 0.7 < rock_distance
	var body := StaticBody3D.new()
	body.collision_layer = 1
	root.add_child(body)
	# ---- oaks (only in oak country; the sakura trees keep to the rest of the world)
	if oaks_enabled and near_tree and oak_density > 0.0:
		var biome := 1.0
		if terrain.has_method("oak_biome_at"):
			biome = float(terrain.call("oak_biome_at", cc.x, cc.y))
		var fv := _forest.get_noise_2d(cc.x, cc.y) * 0.5 + 0.5                  # 0..1: where the woods are inside oak country
		var wood := smoothstep(0.3 * oak_clearings + 0.05, 0.55, fv)
		var count := int(round(wood * 13.0 * oak_density + rng.randf() * 1.5)) if biome > 0.02 else 0
		var snowy := terrain.has_method("snowy_at") and float(terrain.call("snowy_at", cc.x, cc.y)) > 0.45
		if snowy:
			_make_snow_variants()
		var variants: Array = _oak_variants_snow if (snowy and not _oak_variants_snow.is_empty()) else _oak_variants
		var per_variant: Array = [[], [], [], [], []]
		var stumps: Array = [[], [], [], [], []]
		var items: Array = []
		for n in count:
			var x := x0 + rng.randf() * cell_size
			var z := z0 + rng.randf() * cell_size
			var s := rng.randf_range(oak_min_size, oak_max_size)
			var yaw := rng.randf() * TAU
			var v := rng.randi() % 5
			if Vector2(x, z).length() < spawn_clear_radius:
				continue
			if terrain.has_method("oak_biome_at") and float(terrain.call("oak_biome_at", x, z)) < 0.5:
				continue
			if terrain.call("is_wet_at", x, z, 2.5):
				continue
			if terrain.has_method("stone_at") and float(terrain.call("stone_at", x, z)) > 0.3:
				continue                                         # trees don't grow on stone
			var h: float = terrain.call("height_at", x, z)
			var sl := absf(float(terrain.call("height_at", x + 1.5, z)) - float(terrain.call("height_at", x - 1.5, z))) + absf(float(terrain.call("height_at", x, z + 1.5)) - float(terrain.call("height_at", x, z - 1.5)))
			if sl > 1.6 or h > 60.0:
				continue
			var id := Vector3i(k.x, k.y, n)
			var tf := Transform3D(Basis(Vector3.UP, yaw).scaled(Vector3.ONE * s), Vector3(x, h, z))
			if _burned.has(id):
				(stumps[v] as Array).append(Transform3D(Basis(Vector3.UP, yaw).scaled(Vector3(s, s * 0.3, s)), Vector3(x, h, z)))
				continue
			var item := {"id": id, "pos": Vector3(x, h, z), "s": s, "v": v, "yaw": yaw, "tf": tf, "state": 0, "snow": snowy, "mm": null, "idx": 0, "cs": null, "root": root}
			(per_variant[v] as Array).append(tf)
			item["idx"] = (per_variant[v] as Array).size() - 1
			if tree_collision:
				var cs := CollisionShape3D.new()
				var cyl := CylinderShape3D.new()
				cyl.radius = 0.38 * s
				cyl.height = 4.0 * s
				cs.shape = cyl
				cs.position = Vector3(x, h + 2.0 * s, z)
				body.add_child(cs)
				item["cs"] = cs
			items.append(item)
		for v in 5:
			var arr: Array = per_variant[v]
			if not arr.is_empty():
				var mm := _add_multi(root, variants[v], arr, tree_distance + cell_size)
				for it in items:
					if int(it["v"]) == v:
						it["mm"] = mm
			if not (stumps[v] as Array).is_empty():
				_add_multi(root, _trunk_variants[v], stumps[v], tree_distance + cell_size)
		if not items.is_empty():
			_trees[k] = items
	# ---- rocks
	if rocks_enabled and near_rock and not _rock_meshes.is_empty() and rock_density > 0.0:
		var rv := _rockn.get_noise_2d(cc.x, cc.y) * 0.5 + 0.5
		var count := int(round((2.0 + rv * 6.0) * rock_density + rng.randf() * 2.0))
		var per_rock: Array = []
		for i in _rock_meshes.size():
			per_rock.append([])
		var boulders: Array = []
		_cur_cell = k
		_cur_rock_n = 0
		_cur_rocks = []
		for n in count:
			var x := x0 + rng.randf() * cell_size
			var z := z0 + rng.randf() * cell_size
			var s := rng.randf_range(rock_min_size, rock_max_size)
			if rng.randf() < 0.2:
				s *= 1.8
			_place_rock(x, z, s, rng, per_rock, body, false, boulders)
		if stone_rocks and terrain.has_method("stone_at"):
			var st := float(terrain.call("stone_at", cc.x, cc.y))
			if st > 0.15:
				for n in int(round(st * float(stone_rock_extra))):
					var x := x0 + rng.randf() * cell_size
					var z := z0 + rng.randf() * cell_size
					if float(terrain.call("stone_at", x, z)) < 0.25:
						continue
					_place_rock(x, z, rng.randf_range(stone_min_size, stone_max_size), rng, per_rock, body, false, boulders)
		if rng.randf() < boulder_chance * rock_density:
			var x := x0 + rng.randf() * cell_size
			var z := z0 + rng.randf() * cell_size
			_place_rock(x, z, rng.randf_range(7.0, 12.0), rng, per_rock, body, true, boulders)
		# pebbles round the water: a few small stones where the ground meets a river or the shore
		for i in _rock_meshes.size():
			var arr: Array = per_rock[i]
			if arr.is_empty():
				continue
			var rmm := _add_multi(root, _rock_meshes[i]["mesh"], arr, rock_distance + cell_size, _rock_material)
			for rr in _cur_rocks:
				if int(rr["vi"]) == i:
					rr["mm"] = rmm
		_rocks[k] = _cur_rocks
	# ---- fallen log
	if logs_enabled and _log_mesh != null and near_rock and rng.randf() < log_chance:
		var x := x0 + rng.randf() * cell_size
		var z := z0 + rng.randf() * cell_size
		if Vector2(x, z).length() > spawn_clear_radius and not bool(terrain.call("is_wet_at", x, z, 2.5)):
			var h: float = terrain.call("height_at", x, z)
			var yaw := rng.randf() * TAU
			var ls := log_size * rng.randf_range(0.8, 1.3)
			# lies along its long axis (the model's z), resting on the ground
			var y_off := -_log_aabb.position.y * ls + 0.02
			var tf := Transform3D(Basis(Vector3.UP, yaw).scaled(Vector3.ONE * ls), Vector3(x, h + y_off - 0.03, z))
			_add_multi(root, _log_mesh, [tf], rock_distance + cell_size)
			if rock_collision:
				var cs := CollisionShape3D.new()
				var bx := BoxShape3D.new()
				bx.size = Vector3(_log_aabb.size.x, _log_aabb.size.y, _log_aabb.size.z) * ls * 0.9
				cs.shape = bx
				cs.transform = Transform3D(Basis(Vector3.UP, yaw), Vector3(x, h + bx.size.y * 0.5, z)) * Transform3D(Basis.IDENTITY, (_log_aabb.get_center() - Vector3(0, _log_aabb.position.y + _log_aabb.size.y * 0.5, 0)) * ls)
				body.add_child(cs)
	return root


func _plain_rock_material() -> StandardMaterial3D:
	var m: StandardMaterial3D = null
	if not _rock_meshes.is_empty():
		var mesh: Mesh = _rock_meshes[0]["mesh"]
		if mesh.get_surface_count() > 0 and mesh.surface_get_material(0) is StandardMaterial3D:
			m = (mesh.surface_get_material(0) as StandardMaterial3D).duplicate() as StandardMaterial3D
	if m == null:
		m = StandardMaterial3D.new()
		m.albedo_color = Color(0.48, 0.46, 0.44)
	m.emission_enabled = false
	m.rim_enabled = false
	m.backlight_enabled = false
	m.clearcoat_enabled = false
	m.metallic = 0.0
	m.metallic_specular = 0.2
	m.roughness = 1.0
	m.albedo_color = m.albedo_color.darkened(0.08)
	return m


func _place_rock(x: float, z: float, s: float, rng: RandomNumberGenerator, per_rock: Array, body: StaticBody3D, boulder: bool, boulders: Array) -> void:
	var rid := Vector3i(_cur_cell.x, _cur_cell.y, _cur_rock_n)
	_cur_rock_n += 1
	if Vector2(x, z).length() < spawn_clear_radius:
		return
	if terrain.call("is_wet_at", x, z, 0.5):
		return
	var h: float = terrain.call("height_at", x, z)
	var vi := rng.randi() % _rock_meshes.size()
	var rec := {"id": rid, "pos": Vector3(x, h, z), "s": s, "vi": vi, "mm": null, "idx": 0, "cs": null, "r": 0.0}
	if boulder:
		vi = rng.randi() % _rock_meshes.size()
	var aabb: AABB = _rock_meshes[vi]["aabb"]
	var yaw := rng.randf() * TAU
	var tilt := Vector3(rng.randf_range(-0.12, 0.12), 0.0, rng.randf_range(-0.12, 0.12))
	var basis := Basis(Vector3.UP, yaw) * Basis(Vector3.RIGHT, tilt.x) * Basis(Vector3.BACK, tilt.z)
	var squash := rng.randf_range(0.8, 1.25)
	basis = basis.scaled(Vector3(s, s * squash, s))
	var rr0 := maxf(aabb.size.x, aabb.size.z) * s * 0.42
	var low := h
	for a in 8:                                                  # on a slope the rock is set into the lowest ground under it, so it never hangs in the air
		var ang := float(a) * TAU / 8.0
		low = minf(low, float(terrain.call("height_at", x + cos(ang) * rr0 * 0.9, z + sin(ang) * rr0 * 0.9)))
	var sink := aabb.position.y * s * squash + aabb.size.y * s * squash * 0.22      # sits a little into the ground
	var rock_tf := Transform3D(basis, Vector3(x, minf(h, low + 0.1) - sink, z))
	rec["tf"] = rock_tf
	rec["gy"] = h
	rec["cr"] = rr0
	rec["r"] = maxf(aabb.size.x, aabb.size.z) * s * 0.42
	rec["boulder"] = boulder
	if _mined.has(rid):
		return                                                 # this rock has been broken up
	(per_rock[vi] as Array).append(rock_tf)
	rec["idx"] = (per_rock[vi] as Array).size() - 1
	_cur_rocks.append(rec)
	if rock_collision and s > small_rock_collision_size:
		var cs := CollisionShape3D.new()
		var sp := SphereShape3D.new()
		sp.radius = maxf(aabb.size.x, aabb.size.z) * s * 0.42
		cs.shape = sp
		cs.position = Vector3(x, h + sp.radius * 0.2, z)
		body.add_child(cs)
		rec["cs"] = cs


func _add_multi(root: Node3D, mesh: Mesh, transforms: Array, vis_end: float, mat: Material = null) -> MultiMesh:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = mesh
	mm.instance_count = transforms.size()
	for i in transforms.size():
		mm.set_instance_transform(i, transforms[i])
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	if mat != null:
		mmi.material_override = mat
	root.add_child(mmi)
	mmi.global_transform = Transform3D.IDENTITY
	return mm


## Makes a copy of a mesh with fewer triangles (the log model is a very detailed scan). Picks the first level of detail at or under the target.
func _simplify(mesh: Mesh, target_tris: int) -> Mesh:
	var im := ImporterMesh.new()
	for s in mesh.get_surface_count():
		im.add_surface(Mesh.PRIMITIVE_TRIANGLES, mesh.surface_get_arrays(s), [], {}, mesh.surface_get_material(s), "")
	im.generate_lods(25.0, 60.0, [])
	var out := ArrayMesh.new()
	for s in im.get_surface_count():
		var arrays := mesh.surface_get_arrays(s)
		var n := im.get_surface_lod_count(s)
		var pick := -1
		for l in n:
			pick = l
			if im.get_surface_lod_indices(s, l).size() / 3 <= target_tris:
				break
		if pick >= 0:
			arrays[Mesh.ARRAY_INDEX] = im.get_surface_lod_indices(s, pick)
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		out.surface_set_material(s, mesh.surface_get_material(s))
	return out


# ---------------------------------------------------------------- fire: world_hazards.gd finds and burns oaks through these
## Every standing oak within `radius` (flat distance) of pos: [{id, pos, h}].
func trees_near(pos: Vector3, radius: float) -> Array:
	var out: Array = []
	var c0 := Vector2i(floori((pos.x - radius) / cell_size), floori((pos.z - radius) / cell_size))
	var c1 := Vector2i(floori((pos.x + radius) / cell_size), floori((pos.z + radius) / cell_size))
	for i in range(c0.x, c1.x + 1):
		for j in range(c0.y, c1.y + 1):
			var items = _trees.get(Vector2i(i, j))
			if items == null:
				continue
			for it in items:
				if int(it["state"]) != 0:
					continue
				var p: Vector3 = it["pos"]
				if Vector2(p.x - pos.x, p.z - pos.z).length() <= radius:
					out.append({"id": it["id"], "pos": p, "h": 4.5 * float(it["s"])})
	return out


func _find_tree(id: Vector3i) -> Dictionary:
	var items = _trees.get(Vector2i(id.x, id.y))
	if items == null:
		return {}
	for it in items:
		if it["id"] == id:
			return it
	return {}


## The oak starts to burn: it becomes its own object so its leaves can scorch and go black.
func burn_start(id: Vector3i) -> void:
	var it := _find_tree(id)
	if it.is_empty() or int(it["state"]) != 0:
		return
	it["state"] = 1
	var mm := it["mm"] as MultiMesh
	if mm != null:
		mm.set_instance_transform(int(it["idx"]), Transform3D(Basis.from_scale(Vector3.ZERO), it["pos"]))
	var root := it["root"] as Node3D
	if not is_instance_valid(root):
		return
	var mi := MeshInstance3D.new()
	var sn := bool(it.get("snow", false)) and not _oak_variants_snow.is_empty()
	mi.mesh = (_oak_variants_snow if sn else _oak_variants)[int(it["v"])]
	var lm := (_leaf_snow if sn else _leaf).duplicate() as StandardMaterial3D
	var bm := (_bark_snow if sn else _bark).duplicate() as StandardMaterial3D
	mi.set_surface_override_material(0, bm)
	mi.set_surface_override_material(1, lm)
	mi.top_level = true
	root.add_child(mi)
	mi.global_transform = it["tf"]
	it["node"] = mi
	var tw := mi.create_tween().set_parallel(true)
	tw.tween_property(lm, "albedo_color", Color(0.1, 0.07, 0.04), 9.0)
	tw.tween_property(bm, "albedo_color", Color(0.18, 0.15, 0.13), 9.0)


## An axe hit leaves a chop mark on the trunk (on the side facing `from`).
func chop_mark(id: Vector3i, hit_y: float, from: Vector3) -> void:
	var it := _find_tree(id)
	if it.is_empty() or int(it["state"]) != 0:
		return
	var root := it["root"] as Node3D
	if not is_instance_valid(root):
		return
	var p: Vector3 = it["pos"]
	var sc := float(it["s"])
	var marks: Array = it.get("marks", [])
	var y := clampf(hit_y, p.y + 0.5, p.y + 1.7 * sc)
	marks.append(ChopMarks.add(root, p, 0.38 * sc, y, from, marks.size() + id.z * 13))
	it["marks"] = marks


## The player chops an oak down: it topples and lies there as a plain trunk, and is a stump when the square is rebuilt.
func chop_tree(id: Vector3i, push: Vector3 = Vector3.ZERO) -> bool:
	var it := _find_tree(id)
	if it.is_empty() or int(it["state"]) != 0:
		return false
	it["state"] = 2
	_burned[id] = true
	var mm := it["mm"] as MultiMesh
	if mm != null:
		mm.set_instance_transform(int(it["idx"]), Transform3D(Basis.from_scale(Vector3.ZERO), it["pos"]))
	var cs = it["cs"]
	if cs != null and is_instance_valid(cs):
		(cs as CollisionShape3D).set_deferred("disabled", true)
	var root := it["root"] as Node3D
	if not is_instance_valid(root):
		return true
	var sc := float(it["s"])
	var base: Vector3 = it["pos"]
	for mk in it.get("marks", []):                              # the cuts above the stump fall with the tree; the low ones stay in the stump
		if is_instance_valid(mk) and (mk as Node3D).global_position.y > base.y + 1.1 * sc:
			(mk as Node).queue_free()
	var stump := MeshInstance3D.new()                           # the trunk's bottom stays in the ground
	stump.mesh = _trunk_variants[int(it["v"])]
	stump.set_surface_override_material(0, _bark)
	stump.top_level = true
	root.add_child(stump)
	stump.global_transform = Transform3D(Basis(Vector3.UP, float(it["yaw"])).scaled(Vector3(sc, sc * 0.3, sc)), base)
	var node := MeshInstance3D.new()
	node.mesh = _trunk_variants[int(it["v"])]
	node.set_surface_override_material(0, _bark)
	node.top_level = true
	root.add_child(node)
	var p: Vector3 = it["pos"]
	var start: Transform3D = it["tf"]
	node.global_transform = start
	var dir := Vector3(push.x, 0.0, push.z)
	if dir.length() < 0.01:
		var a := float(it["yaw"]) * 3.1
		dir = Vector3(cos(a), 0.0, sin(a))
	var axis := Vector3.UP.cross(dir.normalized())
	var tw := node.create_tween()
	tw.tween_method(func(f: float) -> void:
		node.global_transform = Transform3D(Basis(axis, f * deg_to_rad(86.0)) * start.basis, p), 0.0, 1.0, 1.6).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	return true


## The oak has burned: the leaves are gone, the black trunk topples and lies there; it will be a stump if the square is rebuilt.
func burn_finish(id: Vector3i) -> void:
	var it := _find_tree(id)
	if it.is_empty() or int(it["state"]) == 2:
		return
	if int(it["state"]) == 0:
		burn_start(id)
	it["state"] = 2
	_burned[id] = true
	var cs = it["cs"]
	if cs != null and is_instance_valid(cs):
		(cs as CollisionShape3D).set_deferred("disabled", true)
	var mi = it.get("node")
	if mi == null or not is_instance_valid(mi):
		return
	var node := mi as MeshInstance3D
	node.mesh = _trunk_variants[int(it["v"])]
	node.set_surface_override_material(0, _charred)
	var p: Vector3 = it["pos"]
	var a := float(it["yaw"]) * 3.1 + float(id.z)
	var axis := Vector3(cos(a), 0.0, sin(a))
	var start := node.global_transform
	var tw := node.create_tween()
	tw.tween_method(func(f: float) -> void:
		node.global_transform = Transform3D(Basis(axis, f * deg_to_rad(86.0)) * start.basis, p), 0.0, 1.0, 2.2).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)


# ---------------------------------------------------------------- mining rocks
## The rock nearest a spot (within reach of a pickaxe swing): {id, pos, s, r, boulder}, or an empty dictionary.
func rock_near(p: Vector3, radius: float = 1.0) -> Dictionary:
	var best := {}
	var bd := 1.0e9
	var ck := Vector2i(floori(p.x / cell_size), floori(p.z / cell_size))
	for i in range(ck.x - 1, ck.x + 2):
		for j in range(ck.y - 1, ck.y + 2):
			var list = _rocks.get(Vector2i(i, j))
			if list == null:
				continue
			for rr in list:
				if _mined.has(rr["id"]):
					continue
				var c: Vector3 = rr["pos"]
				c.y += float(rr["r"]) * 0.35
				var d := c.distance_to(p) - float(rr["r"])
				if d < radius and d < bd:
					bd = d
					best = rr
	return best


## A pickaxe hit wears the rock down: it shrinks into the ground (f = 1 is whole, 0 is gone).
func shrink_rock(id: Vector3i, f: float) -> void:
	for k in _rocks.keys():
		for rr in _rocks[k]:
			if rr["id"] == id and not _mined.has(id):
				f = clampf(f, 0.05, 1.0)
				var tf: Transform3D = rr["tf"]
				var g := Vector3((rr["pos"] as Vector3).x, float(rr["gy"]), (rr["pos"] as Vector3).z)
				var nt := Transform3D(tf.basis * f, g + (tf.origin - g) * f)
				var mm = rr["mm"]
				if mm != null:
					(mm as MultiMesh).set_instance_transform(int(rr["idx"]), nt)
				var cs = rr["cs"]
				if cs != null and is_instance_valid(cs):
					((cs as CollisionShape3D).shape as SphereShape3D).radius = maxf(float(rr["cr"]) * f, 0.1)
				return


## Breaks a rock: it vanishes (it stays gone), leaving its collision open.
func mine_rock(id: Vector3i) -> bool:
	for k in _rocks.keys():
		for rr in _rocks[k]:
			if rr["id"] == id and not _mined.has(id):
				_mined[id] = true
				var mm = rr["mm"]
				if mm != null:
					(mm as MultiMesh).set_instance_transform(int(rr["idx"]), Transform3D(Basis.from_scale(Vector3.ZERO), rr["pos"]))
				var cs = rr["cs"]
				if cs != null and is_instance_valid(cs):
					(cs as CollisionShape3D).set_deferred("disabled", true)
				return true
	return false
