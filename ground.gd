extends Node3D
## Minecraft-style endless terrain, generated chunk by chunk from noise (no ground.glb needed).
## This replaces the old ground_chunks.gd. Keep it on the same Node3D at the world origin (position 0,0,0, no rotation or scale).
##
## - Every chunk's height comes from world coordinates, so neighbouring chunks always join perfectly, and the same seed
##   always gives the same world.
## - Rolling hills, flat plains, fine bumps, and the occasional big mountain (rock on steep or high ground, snow on peaks). Mountains differ in
##   height, and come in several kinds: rounded peaks, craggy peaks, flat-topped mesas with steep walls, stepped terraces of cliffs,
##   and one-sided cliffs with a sheer face (see mountain_height_variation and mountain_wall_chance).
## - Chunks are only drawn when they are close to you or inside the camera's view. Chunks behind you lose their mesh after
##   a short delay, but their COLLISION stays loaded (around you, and around anything in the groups listed below),
##   so enemies, bullets and anything else that is happening keeps running on solid ground. Nothing else in your game
##   is paused, hidden or touched by this script.
## - Level of detail. Chunks close to you are built at full detail, chunks further out at half and then a quarter
##   of the detail. On top of a mountain, where almost the whole world is in view, this makes generating and drawing the
##   distant ground many times cheaper. Small "skirts" under each chunk's edge hide any crack between two detail levels.
## - NEW: background threads. Working out a chunk's ground (thousands of noise lookups) used to happen in the middle of a
##   frame and caused stutters while you ran. Now it is done on worker threads, and the main thread only turns finished
##   chunks into meshes and collision, a couple per frame.
##
## - NEW: floating objects. The ground looks through your scene for a MeshInstance3D and a CollisionShape3D in the same spot
##   (an object you can see AND walk into). If its bottom is floating above the ground, the terrain rises up underneath it and
##   meets the bottom. Enemies, trees, the player and anything that moves are ignored. Meshes with no collision, and collision
##   with no mesh, are left alone. It is found automatically when the game starts. Put a node in the group "no_terrain_attach"
##   to leave it alone, or in the group "terrain_attach" to force it to count even if it is a mover.
##
## Handy for your other scripts:  get_node("Terrain").height_at(x, z)  returns the ground height at any spot
## (including the ground built up under floating objects).

# -------------------------
# WORLD
# -------------------------
@export var player: Node3D                             # leave empty to find a node in group "player", or one named "Player"
@export var use_save_seed := true                      # use the world seed from the title / load screen when there is one
@export var seed_value := 0                            # 0 = a new random world every run. Any other number = that exact world.
@export var chunk_size := 32.0                         # metres per chunk side
@export var chunk_resolution := 24                     # grid cells per chunk side at FULL detail (higher = smoother ground, slower to generate)
@export var render_distance := 16                      # how many chunks out can be drawn (radius). 16 x 32 m = 512 m
@export var max_jobs := 3                              # NEW: chunks being worked out on background threads at once (raise on a many-core PC)
@export var installs_per_frame := 2                    # NEW: finished chunks turned into meshes / collision per frame (lower if it stutters)

# -------------------------
# TERRAIN SHAPE
# -------------------------
@export_group("Terrain shape")
@export var hill_height := 5.0                         # height of the rolling hills (metres)
@export var hill_wavelength := 140.0                   # distance between hills (metres)
@export var plains_wavelength := 420.0                 # size of the flat plains and hilly regions
@export var detail_height := 0.5                       # small bumps on top of everything (more variation up close)
@export var detail_wavelength := 14.0
@export_range(0.0, 1.0) var mountain_amount := 0.35    # chance that each mountain slot holds a mountain (0 = none, 1 = every slot)
@export_group("Biomes")
@export var oak_biome_enabled := true                             # the world has oak country and sakura country; they do not mix
@export var oak_biome_size := 1300.0                              # how big each region is (metres, wavelength of the noise)
@export_range(0.0, 1.0) var oak_biome_threshold := 0.5            # lower = more oak country, higher = less
@export var oak_grass_color := Color(0.27, 0.4, 0.15)             # the grass in oak country is a deeper, olive green
@export_group("Volcanoes")
@export var volcano_height_boost := 2.2                           # volcanoes are this many times taller than ordinary mountains
@export var volcano_min_height := 150.0                           # and never lower than this
@export_range(0.0, 1.0) var volcano_chance := 0.05             # share of mountains that are volcanoes (a cone with a crater of lava)
@export var mountain_height := 100.0                   # how high a typical mountain stands above the ground (metres); each one varies a bit
@export_range(0.0, 1.0) var mountain_height_variation := 0.6   # how much the height differs from mountain to mountain (0 = all alike, 1 = from low hills to giants)
@export_range(0.0, 1.0) var mountain_wall_chance := 0.5        # share of mountains with flat walls and sheer faces (flat-topped mesas, stepped terraces, one-sided cliffs). The rest are peaks.
@export var mountain_radius := 260.0                   # how wide a typical mountain is, from its middle to its foot (metres)
@export var mountain_spacing := 700.0                  # size of the grid of mountain slots (metres): bigger = mountains further apart
@export var spawn_flat_radius := 40.0                  # ground around the world origin stays flat, so you never start inside a mountain
@export var ranges_enabled := true                     # long chains of CONNECTED mountains (on top of the single mountains above)
@export var range_height := 120.0                      # how high the ridge line of a range stands (metres); the peaks along it vary a lot
@export var range_wavelength := 3200.0                 # bigger = ranges further apart and longer
@export_range(0.05, 0.6) var range_width := 0.2        # how wide each range is (about 560 m across at the default)
@export_range(0.0, 1.0) var range_coverage := 0.5      # how much of the world has ranges (lower = a few long chains with open land between)
@export var range_clear_radius := 450.0                # no range closer to the start than this

# -------------------------
# SANDBOX: digging and building up the ground (sandbox.gd calls these)
# -------------------------
var _edits := {}                                       # Vector2i (1 m cell) -> metres built up (+) or dug out (-). Only ever replaced as a whole, so threads can read it.
var _dirty: Array = []                                 # [Rect2, frames left]: areas to rebuild again (a chunk being made on a thread would come back stale)


var _edit_mutex := Mutex.new()                         # the worker threads read the edits while the game thread changes them
var _has_edits := false


func _edit_at(x: float, z: float) -> float:
	var fx := floorf(x)
	var fz := floorf(z)
	var tx := x - fx
	var tz := z - fz
	var ix := int(fx)
	var iz := int(fz)
	_edit_mutex.lock()
	var a := float(_edits.get(Vector2i(ix, iz), 0.0))
	var b := float(_edits.get(Vector2i(ix + 1, iz), 0.0))
	var c := float(_edits.get(Vector2i(ix, iz + 1), 0.0))
	var d := float(_edits.get(Vector2i(ix + 1, iz + 1), 0.0))
	_edit_mutex.unlock()
	return lerpf(lerpf(a, b, tx), lerpf(c, d, tx), tz)


## Digs (amount > 0) or builds up (amount < 0) the ground in a round, soft-edged patch. Returns how much earth moved (cubic-metre-ish).
func edit_terrain(p: Vector3, radius: float, amount: float) -> float:
	var e := _edits
	var moved := 0.0
	_edit_mutex.lock()
	var r := ceili(radius)
	var bx := int(floorf(p.x))
	var bz := int(floorf(p.z))
	for dx in range(-r, r + 2):
		for dz in range(-r, r + 2):
			var cx := bx + dx
			var cz := bz + dz
			var dist := Vector2(float(cx) - p.x, float(cz) - p.z).length()
			if dist >= radius:
				continue
			var f := 1.0 - smoothstep(0.0, radius, dist)
			var k := Vector2i(cx, cz)
			var old := float(e.get(k, 0.0))
			var nv := clampf(old - amount * f, -max_dig_depth, 14.0)
			moved += absf(nv - old)
			if absf(nv) < 0.01:
				e.erase(k)
			else:
				e[k] = nv
	_edit_mutex.unlock()
	_has_edits = not _edits.is_empty()
	refresh_rect(Rect2(p.x - radius - 4.0, p.z - radius - 4.0, radius * 2.0 + 8.0, radius * 2.0 + 8.0))
	return moved


@export var max_dig_depth := 14.0                    # how far the ground can be dug down (below that is bedrock: dig through it to reach the caves)
var _redo := {}                                        # chunks to re-make in place after the ground was dug, so the ground under you never disappears


## Digs out a ball of earth centred on p (on a slope, a wall or the ground alike): wherever the surface passes through the ball it is cut back to the ball's lower half.
## Returns how many columns were cut.
func dig_sphere(p: Vector3, r: float) -> int:
	var cuts := {}
	var bx := int(floorf(p.x))
	var bz := int(floorf(p.z))
	var ri := ceili(r)
	for dx in range(-ri, ri + 2):
		for dz in range(-ri, ri + 2):
			var cx := bx + dx
			var cz := bz + dz
			var d2 := (float(cx) - p.x) * (float(cx) - p.x) + (float(cz) - p.z) * (float(cz) - p.z)
			if d2 >= r * r:
				continue
			var s := sqrt(r * r - d2)
			var yb := p.y - s
			var yt := p.y + s
			var h := height_at(float(cx), float(cz))
			if h > yb and h < yt + 0.3:
				cuts[Vector2i(cx, cz)] = yb - h
	if cuts.is_empty():
		return 0
	_edit_mutex.lock()
	for k in cuts:
		var nv := clampf(float(_edits.get(k, 0.0)) + float(cuts[k]), -max_dig_depth, 14.0)
		if absf(nv) < 0.01:
			_edits.erase(k)
		else:
			_edits[k] = nv
	_edit_mutex.unlock()
	_has_edits = not _edits.is_empty()
	refresh_rect(Rect2(p.x - r - 4.0, p.z - r - 4.0, r * 2.0 + 8.0, r * 2.0 + 8.0))
	return cuts.size()


## Digs a hole straight down at p: a round pit with a flat bottom and steep sides, depth metres deeper each time. (Not a bowl that lowers the area.)
## Returns the new depth of the pit's middle below the original ground, or 0 if the ground there cannot be dug deeper.
func dig_hole(p: Vector3, r: float, depth: float) -> float:
	var bx := int(floorf(p.x))
	var bz := int(floorf(p.z))
	var ri := ceili(r)
	var cuts := {}
	var h0 := height_at(p.x, p.z)
	for dx in range(-ri, ri + 2):
		for dz in range(-ri, ri + 2):
			var cx := bx + dx
			var cz := bz + dz
			var d := Vector2(float(cx) - p.x, float(cz) - p.z).length()
			if d >= r:
				continue
			var w := 1.0 - smoothstep(r * 0.6, r, d)               # flat floor, then a steep edge
			var hh := height_at(float(cx), float(cz))
			var cut := -depth * w
			if hh + cut < h0 - depth * 1.6:
				cut = (h0 - depth * 1.6) - hh                         # a hole cannot be much deeper than its middle
			if cut < -0.01:
				cuts[Vector2i(cx, cz)] = cut
	if cuts.is_empty():
		return 0.0
	_edit_mutex.lock()
	var mid := 0.0
	for k in cuts:
		var old := float(_edits.get(k, 0.0))
		var nv := clampf(old + float(cuts[k]), -max_dig_depth, 14.0)
		if nv == old:
			continue
		if absf(nv) < 0.01:
			_edits.erase(k)
		else:
			_edits[k] = nv
	mid = float(_edits.get(Vector2i(bx, bz), 0.0))
	_edit_mutex.unlock()
	_has_edits = not _edits.is_empty()
	refresh_rect(Rect2(p.x - r - 4.0, p.z - r - 4.0, r * 2.0 + 8.0, r * 2.0 + 8.0))
	return -mid


func refresh_rect(r: Rect2) -> void:
	for key in _chunks.keys():
		var cr := Rect2((key.x - 0.5) * chunk_size, (key.y - 0.5) * chunk_size, chunk_size, chunk_size)
		if cr.intersects(r):
			_redo[key] = true


func edit_depth_at(x: float, z: float) -> float:
	return _edit_at(x, z)


func _dispatch_redo() -> void:
	for key in _redo.keys():
		if _jobs.size() >= max_jobs:
			return
		if not _chunks.has(key):
			_redo.erase(key)
			continue
		if _jobs.has(key):
			continue                                        # being made right now with the old ground: do it again after
		var tier := int((_chunks[key] as Dictionary)["data"]["tier"])
		_redo.erase(key)
		var id := WorkerThreadPool.add_task(_job.bind(key, tier), false, "terrain chunk")
		_jobs[key] = { "id": id, "regen": true }


func get_edits() -> PackedFloat32Array:
	var out := PackedFloat32Array()
	_edit_mutex.lock()
	for k in _edits:
		out.append(float((k as Vector2i).x))
		out.append(float((k as Vector2i).y))
		out.append(float(_edits[k]))
	_edit_mutex.unlock()
	return out


func set_edits(flat: PackedFloat32Array) -> void:
	var e := {}
	var i := 0
	while i + 2 < flat.size():
		e[Vector2i(int(flat[i]), int(flat[i + 1]))] = flat[i + 2]
		i += 3
	_edit_mutex.lock()
	_edits = e
	_edit_mutex.unlock()
	_has_edits = not e.is_empty()
	for key in _chunks.keys():
		_redo[key] = true


func _tick_dirty() -> void:
	var i := _dirty.size() - 1
	while i >= 0:
		var d: Array = _dirty[i]
		d[1] = int(d[1]) - 1
		if int(d[1]) % 6 == 0:
			_rebuild_rect(d[0])
		if int(d[1]) <= 0:
			_dirty.remove_at(i)
		i -= 1


# -------------------------
# FLOATING OBJECTS - the ground rises up to meet them
# -------------------------
@export_group("Water")
@export var only_real_water := true                    # water only appears in real lakes, rivers, ponds and the sea. Low ground that isn't one of those stays dry
@export var beds_need_water := true                    # river, lake and sea beds, shores and beaches only appear when water.gd is in the scene to draw the water. Otherwise the ground stays plain grass
@export var water_enabled := true                      # oceans, lakes, ponds and rivers (the water surface itself is drawn by water.gd)
@export var water_level := -3.0                        # height of every water surface (metres). Low ground below this fills with water
@export var ocean_centres: Array[Vector3] = [Vector3(2600.0, 900.0, 1900.0), Vector3(-2400.0, -2800.0, 1600.0)]   # each ocean: x, z, radius (metres). Swimming across one takes many minutes
@export var oceans_enabled := false                     # the giant seas (ocean_centres). Off: no huge patches of water, just lakes, ponds and rivers
@export var dry_plains := false                         # the straw-coloured dry-grass regions. Off: the straw/hay ground only appears inside goblin camps
@export var ocean_depth := 70.0
@export var lakes_enabled := true
@export_range(0.0, 1.0) var lake_chance := 0.55        # chance that each lake slot holds a lake
@export var lake_spacing := 700.0
@export var lake_min_radius := 70.0
@export var lake_max_radius := 130.0
@export var lake_depth := 7.0
@export var ponds_enabled := true
@export var spawn_pond := false                         # a test pond right next to where you start, with an enemy floating in it (turn off when you are done looking at the swimming)
@export var spawn_pond_offset := Vector2(0.0, -24.0)   # where its middle is, in metres from the world origin (x, z)
@export var spawn_pond_radius := 12.0
@export var spawn_pond_enemy := false
@export_range(0.0, 1.0) var pond_chance := 0.4
@export var pond_spacing := 150.0
@export var pond_min_radius := 9.0
@export var pond_max_radius := 16.0
@export var pond_depth := 2.2
@export var rivers_enabled := false                    # the old straight-through rivers; the water cycle below replaces them
@export var river_wavelength := 2400.0                 # bigger = rivers further apart
@export var river_width := 0.03                        # roughly 12 m each side at the default (in noise units)
@export var river_depth := 7.0
@export_range(0.0, 1.0) var river_coverage := 0.55     # how much of the world can have rivers (lower = fewer, longer gaps)
@export var highland_ponds_enabled := true             # separate little lakes with their own water level, sitting on hills and mountains
@export_range(0.0, 1.0) var highland_pond_chance := 0.55
@export var highland_pond_spacing := 110.0
@export var highland_pond_min_radius := 7.0
@export var highland_pond_max_radius := 18.0
@export var highland_pond_depth := 2.6
@export var water_max_land_height := 2.0               # lakes, ponds and rivers fade out on ground higher than this (so none on mountains)
@export_group("Ground materials")
@export var materials_enabled := true                  # patches of bare dirt, gravel, dry sand, clay, mossy rock and volcanic ash
@export var ground_zone_size := 1000.0                 # size of the ground regions (metres): meadows, dry plains, bare earth, stony ground. Textures only appear in their own region
@export var material_patch_size := 160.0               # how big the patches are (metres)
@export var dirt_color := Color(0.43, 0.32, 0.21)
@export var gravel_color := Color(0.56, 0.54, 0.5)
@export var dry_sand_color := Color(0.85, 0.77, 0.53)
@export var clay_color := Color(0.63, 0.4, 0.28)
@export var moss_color := Color(0.2, 0.34, 0.16)
@export var ash_color := Color(0.13, 0.12, 0.12)
@export_group("")
@export var sand_color := Color(0.80, 0.72, 0.50)      # beaches and lake shores
@export_range(0.0, 1.0) var sand_amount := 0.9

@export_group("Water cycle")
@export var cycle_enabled := true                      # snowmelt rivers and springs that run downhill, with waterfalls, ending in lakes, ponds or the sea
@export var cycle_snow_source_height := 40.0           # mountains taller than this feed a snowmelt river
@export_range(0.0, 1.0) var cycle_spring_chance := 0.5 # chance that a hilly 600 m square holds a spring (a river that starts as a pool)
@export var cycle_spring_min_height := 3.0             # springs only rise on ground higher than this
@export var cycle_fall_height := 4.5                   # a river over steep ground drops in waterfalls at least this tall (lower = more, smaller falls)
@export var cycle_rapid_gradient := 0.12               # how steep a river can run along the ground before it turns into waterfalls (0.12 = 12 %)
@export var cycle_river_width := 1.0                   # 1 = normal; 2 = twice as wide rivers
@export var cycle_max_length := 2400.0                 # how far a river runs before it ends in a pond (metres)
@export var cycle_cell_size := 600.0                   # one possible river source per square of this size
var water_rise := 0.0                                  # how far rain and snowmelt have raised every water surface (set by water.gd)
var rivers: RiverNet
var _camp_cache := {}
var _camp_mtx := Mutex.new()

@export_group("Goblin camps")
@export var camps_enabled := true                      # flat clearings for goblin camps (goblin_camps.gd builds the camps on them)
@export var camp_cell_size := 300.0                    # at most one camp per square of this size
@export_range(0.0, 1.0) var camp_chance := 0.8         # chance that a square has a camp (if the ground there is flat enough and dry)
@export var camp_start_clear := 170.0                  # no camps this close to the world origin / your start

@export_group("Snow build-up")
@export var snow_line_high := 70.0                     # with a little snow on the ground, snow only settles above this height (the big mountains)
@export var snow_line_low := -14.0                      # with deep snow on the ground the line drops to here, so hills and patches of the plains get covered too
@export_range(0.0, 1.0) var snow_slope_limit := 0.5    # snow doesn't stay on slopes steeper than this (1 = only flat ground)

@export_group("Floating objects")
@export var attach_floating_objects := true            # objects with BOTH a mesh and a collision shape in the same spot get ground built up to their bottom
@export var attach_max_size := 150.0                   # ignore things wider than this (a huge floor plane, a sky dome...)
@export var attach_overlap := 0.3                      # how much of a mesh and a collision shape must overlap (from above) to count as "the same spot" (0..1)
@export var attach_min_gap := 0.15                     # ignore objects less than this far off the ground (they are just resting on it)
@export var attach_max_gap := 40.0                     # ignore objects higher than this above the ground (clouds, the moon... things that SHOULD float)
@export var attach_margin := 0.3                       # the raised ground reaches this far past the object's edge (metres)
@export var attach_embed := 0.1                        # the raised ground goes this far INTO the bottom of the object, so no sliver of gap is left (metres)
@export var attach_snap_to_grid := true                # stretch the raised patch out to the ground's own mesh grid, so every triangle under the object is fully raised (no gaps at the edges)
@export var attach_blend := 4.0                        # how far past that the raised ground slopes back down to the normal ground (metres)

# -------------------------
# COLOURS (painted into the terrain; multiplied with the grass texture if you add one)
# -------------------------
@export_group("Colours")
@export var grass_color_a := Color(0.30, 0.68, 0.14)
@export var grass_color_b := Color(0.52, 0.78, 0.18)   # grass patches blend between the two colours
@export_range(0.5, 3.0) var grass_brightness := 1.3    # NEW: brightens the whole ground (your grass texture is dark; raise this for brighter, livelier grass)
@export var rock_color := Color(0.44, 0.42, 0.41)
@export var snow_color := Color(0.93, 0.95, 0.98)
@export_range(0.0, 1.0) var rock_slope := 0.85         # steeper than this turns to rock (higher = more rock)
@export var rock_height := 50.0                        # above this height the ground turns to rock
@export var mountain_snow := true                       # permanent snow on the high ground is a separate layer lying on top of the ground (not painted into it)
@export_range(0.0, 1.0) var mountain_snow_cover := 0.2   # how much of the high ground it covers (the weather adds to this)
@export var snow_height := 85.0                        # above this height flatter ground turns to snow (set very high for no snow)

# -------------------------
# GRASS TEXTURE
# -------------------------
@export_group("Grass")
@export var grass_texture: Texture2D                   # drop your seamless grass image here (empty = plain painted colours)
@export var grass_normal_texture: Texture2D            # optional bump map for the grass
@export_range(0.0, 4.0) var grass_normal_strength := 1.0
@export_range(0.0, 1.0) var grass_color_strength := 0.85   # with a texture: how strongly the painted colours tint it (0 = pure texture)
@export var grass_tile_meters := 4.0                   # how many metres one copy of the texture covers (smaller = finer grass)
@export_range(0.0, 1.0) var grass_roughness := 1.0

# -------------------------
# GROUND TEXTURES: drop an image into any slot and that kind of ground uses it. Empty slots keep their painted colour.
# (The seamless images in the textures folder are named after these slots.) Needs at least one slot filled to switch the
# multi-texture ground shader on; the grass slot above is the base layer.
# -------------------------
@export_group("Ground textures")
@export var tex_dirt: Texture2D                        # bare earth patches
@export var tex_dry_grass: Texture2D                   # dry, sandy flats and straw-coloured patches
@export var tex_stone: Texture2D                       # gravel, cliffs and mountain rock
@export var tex_rock_brown: Texture2D                  # clay and brown rock
@export var tex_rock_black: Texture2D                  # volcano slopes, ash and cooled lava
@export var tex_river_bed: Texture2D                   # the bottom of rivers
@export var tex_lake_bed: Texture2D                    # the bottom of lakes and ponds
@export var tex_ocean_bed: Texture2D                   # the sea floor
@export var tex_river_shore: Texture2D                 # river banks
@export var tex_lake_shore: Texture2D                  # lake and pond shores
@export var tex_beach: Texture2D                       # ocean beaches
@export_range(0.0, 1.0) var ground_tint_strength := 0.35   # how much the painted colours still tint the textures (0 = pure photo)
@export var ground_tile_meters := 6.0                  # metres per copy of the flat textures (dirt, sand, shores, beds)
@export var rock_tile_meters := 9.0                    # metres per copy of the rock textures
@export_range(0.0, 3.0) var lava_glow := 1.6           # how brightly cracks in the volcano slopes glow near the crater
@export_group("")

# -------------------------
# LEVEL OF DETAIL - the main fix for lag when standing on a mountain
# -------------------------
@export_group("Level of detail")
@export var lod_enabled := true                        # off = every chunk at full detail, like before
@export var lod_full_chunks := 6                       # chunks this close (radius) are full detail. Never below physics_radius + 1
@export var lod_mid_chunks := 11                       # up to here: half detail. Beyond: a quarter of the detail
@export var skirt_depth := 4.0                         # how far the edge skirts hang down to hide cracks between detail levels (metres)

# -------------------------
# ONLY DRAW WHAT YOU CAN SEE
# -------------------------
@export_group("View")
@export var load_only_in_view := true                  # chunks outside the camera's view are not drawn (off = draw the whole circle)
@export var always_load_radius := 2                    # chunks this close are always drawn, even behind you (no holes when you turn)
@export var far_chunks_cast_shadows := false              # PERFORMANCE: off = only the close, full-detail ground casts shadows (faster)
@export var view_margin := 1.3                         # how generously the view is measured (higher = chunks appear a bit earlier)
@export var unload_delay := 3.0                        # seconds a chunk can stay out of view before its mesh is removed
@export var update_interval := 0.25                    # how often (seconds) the view is checked
@export var mesh_free_delay := 30.0                    # seconds a chunk's mesh stays hidden (so turning back is instant) before it is freed
@export var meshes_per_frame := 4                      # how many chunk meshes may be shown again per frame (keeps turning smooth)
@export var pregenerate_behind := true                 # quietly build the ground behind and beside you ahead of time, so turning never has to generate it
@export var data_keep_extra := 2                       # chunks this far beyond render_distance keep their built ground before it is thrown away

# -------------------------
# COLLISION / KEEP THE WORLD RUNNING
# -------------------------
@export_group("Collision")
@export var physics_radius := 5                        # chunks around the player that always keep their collision, even behind you
@export var keep_physics_around_groups: Array[String] = ["enemy", "terrain_follow"]   # collision is also kept around anything in these groups (add your enemies to one)
@export var safety_floor := true                       # an endless invisible floor far below, so nothing can fall out of the world forever

var _seed := 0
var _n_hills: FastNoiseLite
var _n_detail: FastNoiseLite
var _n_plains: FastNoiseLite
var _n_mask: FastNoiseLite
var _n_ridge: FastNoiseLite
var _n_mat1: FastNoiseLite
var _n_mat2: FastNoiseLite
var _n_patch: FastNoiseLite
var _n_biome: FastNoiseLite
var _n_zone1: FastNoiseLite
var _n_zone2: FastNoiseLite
var water_version := 0                                    # goes up every time a body of water is drained, so the water drawing knows to refresh
var _hp_drain := {}                                       # highland pond key -> metres its water has dropped
var _n_temp: FastNoiseLite
var _n_water: FastNoiseLite
var _n_warp: FastNoiseLite
var _n_zone: FastNoiseLite
var _n_coast: FastNoiseLite
var _n_range: FastNoiseLite
var _n_rzone: FastNoiseLite
var _n_rpeak: FastNoiseLite
var _mtn_cells := {}                                   # Vector2i -> PackedFloat32Array [x, z, radius, height, kind, cos angle, sin angle, steps] for each mountain slot (empty = none)
var _anchors := PackedFloat32Array()                    # NEW: raised ground under floating objects, 6 numbers each: centre x, z, half size x, z, bottom y, blend
var _mtn_mutex := Mutex.new()                          # the mountain memory is used from several threads, so it is locked
var _idx_mutex := Mutex.new()
var _material: Material
var _splat := false                                   # true when the multi-texture ground shader is in use
var _tint_k := 1.0
var _snow_mat: ShaderMaterial
var _snow_cover := 0.0

var _chunks := {}                                      # Vector2i -> { "node", "data", "mesh", "body" }
var _vis_time := {}                                    # Vector2i -> last time (seconds) this chunk was needed for drawing
var _phys_time := {}                                   # Vector2i -> last time (seconds) this chunk was needed for collision
var _queue: Array[Vector2i] = []                       # chunks waiting to be generated (nearest last, so pop_back gives the nearest)
var _bg_queue: Array[Vector2i] = []                    # chunks to build quietly in the background (behind / beside you)
var _mesh_queue: Array[Vector2i] = []                  # chunks whose mesh needs making or showing (nearest last)
var _regen_queue: Array[Vector2i] = []                 # chunks that should be re-built at a different detail level (nearest last)
var _jobs := {}                                        # Vector2i -> { "id": worker task, "regen": bool } chunks being worked out on threads
var _results := {}                                     # Vector2i -> finished chunk data, waiting to be installed (filled by the threads)
var _res_mutex := Mutex.new()
var _data_time := {}                                   # Vector2i -> last time (seconds) the built ground of this chunk was worth keeping
var _indices_cache := {}                               # grid resolution -> triangle list (the same for every chunk of that detail), built once
var _centre_chunk := Vector2i.ZERO                     # the chunk the player is in (updated with the view)
var _timer := 0.0
var _ready_done := false
var _river_timer := 0.0


## Puts a copy of an existing enemy into the spawn pond so you can watch it swim.
func _place_pond_enemy() -> void:
	await get_tree().create_timer(1.0).timeout
	var src := get_tree().get_first_node_in_group("enemy") as Node3D
	if src == null:
		push_warning("terrain_chunks: spawn pond enemy: no node in group \"enemy\" to copy")
		return
	var e: Node3D = null
	if src.scene_file_path != "":
		e = (load(src.scene_file_path) as PackedScene).instantiate() as Node3D
	else:
		e = src.duplicate() as Node3D
	src.get_parent().add_child(e)
	e.global_position = Vector3(spawn_pond_offset.x, water_level - 0.5, spawn_pond_offset.y)


func _ready() -> void:
	_water_drawn = water_enabled and (not beds_need_water or _water_node_present())
	var ps := get_tree().root.get_node_or_null("PlayerStats")
	if ps != null and use_save_seed and int(ps.get("world_seed")) != 0:
		seed_value = int(ps.get("world_seed"))             # the world you picked on the title / load screen
	_seed = seed_value if seed_value != 0 else randi()
	seed_value = _seed                                      # the other scripts (trees, camps, hazards) read it from here
	print("terrain_chunks: seed = ", _seed)
	_setup_noise()
	_n_temp = _make_noise(31, 1400.0, 2)
	if cycle_enabled and water_enabled:
		rivers = RiverNet.new()
		rivers.setup(self, _seed)
	if attach_floating_objects:
		var found := _scan_anchors()
		if found > 0:
			print("terrain_chunks: raised the ground under ", found, " floating object(s)")
	_splat = _any_ground_texture()
	_material = _make_material()
	set_snow_cover(_snow_cover)                          # switches on the permanent mountain snow layer
	_tint_k = 1.0 if _splat else (grass_color_strength if grass_texture != null else 1.0)

	# Build the shared triangle lists now, so the worker threads only ever read them.
	for t in 3:
		var rr := _res_of_tier(t)
		_get_indices(rr, rr + 1)

	if safety_floor:
		var body := StaticBody3D.new()
		body.name = "SafetyFloor"
		var shape := CollisionShape3D.new()
		shape.shape = WorldBoundaryShape3D.new()
		body.add_child(shape)
		body.position.y = -(hill_height + detail_height) - 5.0
		add_child(body)

	_ready_done = true
	_update_chunks()
	if spawn_pond and spawn_pond_enemy and water_enabled:
		_place_pond_enemy.call_deferred()
	# Fill the area right around the player at once, so you never start in a void; the rest streams in.
	while _queue.size() > 0 and (_queue.back() - _chunk_of(_focus_position())).length() <= float(always_load_radius) + 0.5:
		_spawn(_queue.pop_back(), true)
	if rivers != null:
		rivers.main_blocking = false                    # from now on the main thread never waits for rivers


func _exit_tree() -> void:
	# Let any running worker finish before the script goes away.
	for key in _jobs.keys():
		WorkerThreadPool.wait_for_task_completion(int((_jobs[key] as Dictionary)["id"]))
	_jobs.clear()


func _process(delta: float) -> void:
	if not _ready_done:
		return
	_timer -= delta
	if _timer <= 0.0:
		_timer = update_interval
		if _chunk_update_needed():
			_update_chunks()
	if rivers != null:
		_river_timer -= delta
		if _river_timer <= 0.0:
			_river_timer = 0.5
			var fp := _focus_position()
			for ox in [-250.0, 0.0, 250.0]:
				for oz in [-250.0, 0.0, 250.0]:
					rivers.prewarm(fp.x + ox, fp.z + oz)
	if not _redo.is_empty():
		_dispatch_redo()
	_collect_jobs(installs_per_frame)
	_dispatch_jobs()
	_build_meshes(meshes_per_frame)


# -------------------------
# THE HEIGHT OF THE WORLD
# -------------------------
func _make_noise(offset: int, wavelength: float, octaves: int) -> FastNoiseLite:
	var n := FastNoiseLite.new()
	n.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	n.seed = _seed + offset
	n.frequency = 1.0 / maxf(wavelength, 0.01)
	if octaves > 1:
		n.fractal_type = FastNoiseLite.FRACTAL_FBM
		n.fractal_octaves = octaves
	else:
		n.fractal_type = FastNoiseLite.FRACTAL_NONE
	return n


func _setup_noise() -> void:
	_n_hills = _make_noise(1, hill_wavelength, 4)
	_n_detail = _make_noise(2, detail_wavelength, 2)
	_n_plains = _make_noise(3, plains_wavelength, 2)
	_n_mask = _make_noise(4, 300.0, 2)                  # wobbles the outline of each mountain
	_n_ridge = _make_noise(5, 80.0, 3)                  # lumps on the mountain surface
	_n_mat1 = _make_noise(21, material_patch_size, 2)   # where dirt, dry sand lie
	_n_mat2 = _make_noise(22, material_patch_size * 0.7, 2)   # where gravel and clay lie
	_n_patch = _make_noise(6, 22.0, 2)
	_n_biome = _make_noise(31, oak_biome_size, 2)
	_n_zone1 = _make_noise(41, ground_zone_size, 2)      # which ground region you are in: meadow, dry plains, bare earth
	_n_zone2 = _make_noise(42, ground_zone_size * 0.8, 2)   # stony ground
	_n_water = _make_noise(7, river_wavelength, 2)
	_n_warp = _make_noise(8, 450.0, 2)
	_n_zone = _make_noise(9, 3500.0, 1)
	_n_coast = _make_noise(10, 1500.0, 3)
	_n_range = _make_noise(11, range_wavelength, 2)
	_n_rzone = _make_noise(12, range_wavelength * 1.6, 1)
	_n_rpeak = _make_noise(13, 240.0, 3)
	_mtn_cells.clear()


## The natural (noise only) ground height, before any ground is raised under floating objects.
func _base_height(x: float, z: float) -> float:
	var plains := 0.3 + 0.7 * smoothstep(-0.35, 0.45, _n_plains.get_noise_2d(x, z))   # flat regions and hilly regions
	var h := _n_hills.get_noise_2d(x, z) * hill_height * plains
	h += _n_detail.get_noise_2d(x, z) * detail_height
	if mountain_amount > 0.0:
		var cx := floori(x / mountain_spacing)
		var cz := floori(z / mountain_spacing)
		for ox in range(-1, 2):
			for oz in range(-1, 2):
				var m := _mountain_at(Vector2i(cx + ox, cz + oz))
				if m.size() == 0:
					continue
				var dx := x - m[0]
				var dz := z - m[1]
				var reach: float = m[2] * (1.0 + 0.25 * _n_mask.get_noise_2d(x, z))   # wobbles the outline so it isn't a perfect circle
				var d2 := (dx * dx + dz * dz) / (reach * reach)
				if d2 < 1.0:
					var f := 1.0 - d2                                   # 1 in the middle, 0 at the foot
					var ridge := _n_ridge.get_noise_2d(x, z) * 0.5 + 0.5
					var prof := f * f                                   # shape of the slope, 0..1
					var lump := 0.88 + 0.24 * ridge                     # lumpy surface
					match int(m[4]):
						1:   # CRAG: a sharper, craggier peak
							prof = pow(f, 1.45)
							lump = 0.6 + 0.8 * ridge
						2:   # MESA: steep walls all round and a flat top
							prof = smoothstep(0.0, 0.15, f)
							lump = 0.97 + 0.06 * ridge
						5:   # VOLCANO: a steep cone with a crater in the top
							prof = pow(f, 1.12) * (1.0 - 0.14 * smoothstep(0.975, 0.995, f))
							lump = 0.97 + 0.06 * ridge
						3:   # TERRACED: flat ledges with a sheer wall between each one, like layered cliffs
							var steps: float = m[7]
							var t := f * steps
							var fl := floorf(t)
							prof = (fl + smoothstep(0.0, 0.22, t - fl)) / steps
							lump = 0.97 + 0.06 * ridge
						4:   # CLIFF: a sloping tableland that ends in one sheer wall facing a random direction
							var u := (dx * m[5] + dz * m[6]) / m[2]       # -1 at the back .. +1 at the front
							var face := 0.3
							var sheer := 1.0 - smoothstep(face - 0.05, face + 0.05, u)
							var back := lerpf(0.6, 1.0, smoothstep(-1.0, face, u))
							prof = smoothstep(0.0, 0.4, f) * sheer * back
							lump = 0.96 + 0.08 * ridge
					h += m[3] * prof * lump
	if ranges_enabled:
		h += _range_height(x, z)
	var flat_w := smoothstep(spawn_flat_radius, spawn_flat_radius * 2.0, sqrt(x * x + z * z))
	return h * flat_w


## The ground with lakes, ponds and the sea cut in, but no rivers (the rivers are traced down this).
func _hydro_height(x: float, z: float) -> float:
	return _carve_water(x, z, _base_height(x, z))


## The natural (noise only) ground height, with all the water cut in.
func _natural_height(x: float, z: float) -> float:
	var h := _hydro_height(x, z)
	if cycle_enabled and water_enabled and rivers != null:
		h = rivers.carve(x, z, h)
	return h


# -------------------------
# WATER: oceans, lakes, ponds and rivers are hollows cut into the ground below water_level
# -------------------------
func _ihash(a: int, b: int, c: int) -> int:
	var v := a * 374761393 + b * 668265263 + c * 1274126177
	v = (v ^ (v >> 13)) * 1103515245
	v = v ^ (v >> 16)
	return v & 0x7FFFFFFF


func _hfrac(a: int, b: int, c: int) -> float:
	return float(_ihash(a, b, c) & 0xFFFFF) / 1048575.0


## Cuts one round (or river-shaped) hollow into the height h. d = distance from the middle, reff = where the water edge is,
## depth = how deep the middle is, bank = how far past the edge the ground slopes up to its normal height, shelf = how much
## of the inside slopes gently, gate = 0..1 strength (fades the hollow out, e.g. on mountains).
func _basin(h: float, d: float, reff: float, depth: float, bank: float, shelf: float, gate: float) -> float:
	var target := water_level
	var mask := 1.0
	if d < reff:
		target = water_level - depth * (1.0 - smoothstep(reff * (1.0 - shelf), reff, d))
	else:
		mask = 1.0 - smoothstep(0.0, bank, d - reff)
	mask *= gate
	if mask <= 0.0:
		return h
	return _smin(h, lerpf(h, target, mask), 1.2)               # a soft minimum, so the rim of a hollow is rounded rather than creased


static func _smin(a: float, b: float, k: float) -> float:
	var t := clampf(0.5 + 0.5 * (b - a) / k, 0.0, 1.0)
	return lerpf(b, a, t) - k * t * (1.0 - t)


func _carve_water(x: float, z: float, h: float) -> float:
	if not water_enabled:
		return h
	var sw := smoothstep(spawn_flat_radius * 2.5, spawn_flat_radius * 4.0, sqrt(x * x + z * z))    # the start area stays dry
	if sw <= 0.0:
		return h
	var out := h
	for oc in ocean_centres:
		if not oceans_enabled:
			break
		var dx := x - oc.x
		var dz := z - oc.y
		var d2 := dx * dx + dz * dz
		var reach := oc.z * 1.4 + 150.0
		if d2 > reach * reach:
			continue
		var reff := oc.z * (1.0 + 0.2 * _n_coast.get_noise_2d(x, z))
		out = _basin(out, sqrt(d2), reff, ocean_depth, clampf(reff * 0.08, 20.0, 120.0), 0.4, 1.0)
	if lakes_enabled:
		var cx := floori(x / lake_spacing)
		var cz := floori(z / lake_spacing)
		if _hfrac(_seed + 101, cx, cz) < lake_chance:
			var rr := lerpf(lake_min_radius, lake_max_radius, _hfrac(_seed + 102, cx, cz))
			var margin := minf(lake_max_radius * 1.7 + 30.0, lake_spacing * 0.5 - 1.0)
			var lx := float(cx) * lake_spacing + margin + (lake_spacing - 2.0 * margin) * _hfrac(_seed + 103, cx, cz)
			var lz := float(cz) * lake_spacing + margin + (lake_spacing - 2.0 * margin) * _hfrac(_seed + 104, cx, cz)
			var dx := x - lx
			var dz := z - lz
			if dx * dx + dz * dz < rr * rr * 2.9:
				var reff := rr * (1.0 + 0.3 * _n_mask.get_noise_2d(x, z))
				var gate := (1.0 - smoothstep(water_max_land_height, water_max_land_height + 6.0, h)) * (1.0 - smoothstep(water_level + 1.0, water_level + 4.0, _base_height(lx, lz)))   # only on low ground, never in a pit
				out = _basin(out, sqrt(dx * dx + dz * dz), reff, lake_depth, clampf(maxf(reff * 0.1, (h - water_level) * 3.5), 5.0, 60.0), 0.5, gate)
	if ponds_enabled:
		var px := floori(x / pond_spacing)
		var pz := floori(z / pond_spacing)
		if _hfrac(_seed + 201, px, pz) < pond_chance:
			var rr := lerpf(pond_min_radius, pond_max_radius, _hfrac(_seed + 202, px, pz))
			var margin := minf(pond_max_radius * 1.9 + 8.0, pond_spacing * 0.5 - 1.0)
			var qx := float(px) * pond_spacing + margin + (pond_spacing - 2.0 * margin) * _hfrac(_seed + 203, px, pz)
			var qz := float(pz) * pond_spacing + margin + (pond_spacing - 2.0 * margin) * _hfrac(_seed + 204, px, pz)
			if lakes_enabled and _near_lake(qx, qz, rr + 40.0):
				qx = 1.0e9                                              # ponds keep clear of lakes, so the water is spaced evenly
			var dx := x - qx
			var dz := z - qz
			if dx * dx + dz * dz < rr * rr * 2.9:
				var reff := rr * (1.0 + 0.3 * _n_patch.get_noise_2d(x, z))
				var gate := (1.0 - smoothstep(water_max_land_height, water_max_land_height + 6.0, h)) * (1.0 - smoothstep(water_level + 1.0, water_level + 4.0, _base_height(qx, qz)))
				out = _basin(out, sqrt(dx * dx + dz * dz), reff, pond_depth, clampf(maxf(reff * 0.08, (h - water_level) * 3.5), 1.5, 30.0), 0.6, gate)
	if rivers_enabled:
		var wx := x + 140.0 * _n_warp.get_noise_2d(x, z)
		var wz := z + 140.0 * _n_warp.get_noise_2d(x + 777.0, z - 333.0)
		var rn := absf(_n_water.get_noise_2d(wx, wz))
		if rn < river_width * 2.5:
			var zone := smoothstep(0.55 - river_coverage * 1.1, 0.8 - river_coverage * 1.1, _n_zone.get_noise_2d(x, z))
			var gate := zone * (1.0 - smoothstep(water_max_land_height, water_max_land_height + 6.0, h))
			out = _basin(out, rn, river_width, river_depth, river_width * 1.4, 0.7, gate)
	if highland_ponds_enabled:
		out = _highland_carve(x, z, out)
	out = lerpf(h, out, sw)
	if spawn_pond and water_enabled:
		var pdx := x - spawn_pond_offset.x
		var pdz := z - spawn_pond_offset.y
		var pd := sqrt(pdx * pdx + pdz * pdz)
		if pd < spawn_pond_radius + 14.0:
			out = _basin(out, pd, spawn_pond_radius, pond_depth, 3.0, 0.6, 1.0)
	if only_real_water:
		# low ground that no lake, river, pond or sea has claimed stays dry land instead of becoming a puddle of water
		var carved := h - out
		var unclaimed := 1.0 - smoothstep(0.0, 1.5, carved)
		if unclaimed > 0.0 and out < water_level + 0.6:
			out = lerpf(out, water_level + 0.6, unclaimed)
	return out


## The highland pond of one grid cell: (x, z, radius, water level), radius 0 when the cell has none. Each sits in a hollow with
## its own level and a raised rim, so it holds water wherever it is, even high on a mountain.
func _highland_pond(i: int, j: int) -> Vector4:
	if _hfrac(_seed + 301, i, j) >= highland_pond_chance:
		return Vector4(0, 0, 0, 0)
	var rr := lerpf(highland_pond_min_radius, highland_pond_max_radius, _hfrac(_seed + 302, i, j))
	var margin := minf(highland_pond_max_radius * 2.0 + 10.0, highland_pond_spacing * 0.5 - 1.0)
	var qx := float(i) * highland_pond_spacing + margin + (highland_pond_spacing - 2.0 * margin) * _hfrac(_seed + 303, i, j)
	var qz := float(j) * highland_pond_spacing + margin + (highland_pond_spacing - 2.0 * margin) * _hfrac(_seed + 304, i, j)
	var hc := _base_height(qx, qz)
	if hc < water_max_land_height + 1.0:
		return Vector4(0, 0, 0, 0)                       # low ground is the job of the lakes, rivers and sea
	if sqrt(qx * qx + qz * qz) < spawn_flat_radius * 4.0:
		return Vector4(0, 0, 0, 0)
	var lo := hc
	var hi := hc
	for k in 6:
		var a := TAU * float(k) / 6.0
		var hh := _base_height(qx + cos(a) * rr * 1.2, qz + sin(a) * rr * 1.2)
		lo = minf(lo, hh)
		hi = maxf(hi, hh)
	if hi - lo > rr * 0.55:
		return Vector4(0, 0, 0, 0)                       # too steep to hold a pool
	return Vector4(qx, qz, rr, lerpf(lo, hi, 0.35) - 0.2)


func _highland_cell_near(x: float, z: float, pad: float) -> Vector4:
	var i0 := floori((x - pad) / highland_pond_spacing)
	var i1 := floori((x + pad) / highland_pond_spacing)
	var j0 := floori((z - pad) / highland_pond_spacing)
	var j1 := floori((z + pad) / highland_pond_spacing)
	for i in range(i0, i1 + 1):
		for j in range(j0, j1 + 1):
			var p := _highland_pond(i, j)
			if p.z > 0.0:
				var d := Vector2(x - p.x, z - p.y).length()
				if d < p.z * 1.3 + pad:
					return p
	return Vector4(0, 0, 0, 0)


func _highland_carve(x: float, z: float, h: float) -> float:
	var p := _highland_cell_near(x, z, 12.0)
	if p.z <= 0.0:
		return h
	var reff := p.z
	var d := Vector2(x - p.x, z - p.y).length()
	var level := p.w
	var e := d - reff
	if e < 0.0:
		var floor_y := level - highland_pond_depth * (1.0 - smoothstep(reff * 0.4, reff, d))
		return floor_y
	var bank := 12.0
	if e > bank:
		return h
	var w := smoothstep(0.0, 6.0, e)
	var tgt := maxf(h, level + 0.7)
	var mixed := lerpf(level, tgt, w)
	return lerpf(mixed, h, smoothstep(6.0, bank, e))


## Scooping water takes it out of the pond or lake it came from: its level drops by amount (metres). False for the sea and rivers.
func drain_water(x: float, z: float, amount: float) -> bool:
	var p := _highland_cell_near(x, z, 2.0)
	if p.z > 0.0 and Vector2(x - p.x, z - p.y).length() < p.z + 1.5:
		var k := Vector2i(int(p.x), int(p.y))
		_hp_drain[k] = minf(float(_hp_drain.get(k, 0.0)) + amount, highland_pond_depth * 0.85)
		water_version += 1
		return true
	if rivers != null and rivers.drain_pond_at(x, z, amount):
		water_version += 1
		return true
	return false


## The level of a highland pond's water at a spot, NAN when the spot is not in one.
func _highland_surface(x: float, z: float, margin: float = 0.0) -> float:
	var p := _highland_cell_near(x, z, 4.0)
	if p.z <= 0.0:
		return NAN
	var reff := p.z
	if Vector2(x - p.x, z - p.y).length() < reff + margin:
		return p.w - float(_hp_drain.get(Vector2i(int(p.x), int(p.y)), 0.0))
	return NAN


## The height of the water surface at a spot (a river, a pond or the lake / sea), or -1e9 where there is no water.
func water_level_at(x: float, z: float) -> float:
	if not water_enabled:
		return -1e9
	var h := height_at(x, z)
	if cycle_enabled and rivers != null:
		var s := rivers.surface_at(x, z)
		if not is_nan(s) and h < s + water_rise - 0.02:
			return s + water_rise
	var hp := _highland_surface(x, z)
	if not is_nan(hp) and h < hp + water_rise - 0.02:
		return hp + water_rise
	if h < water_level + water_rise - 0.02:
		return water_level + water_rise
	return -1e9


## How deep the water is at a spot (0 = dry land).
func water_depth_at(x: float, z: float) -> float:
	var l := water_level_at(x, z)
	if l < -1e8:
		return 0.0
	return maxf(l - height_at(x, z), 0.0)


func is_water_at(x: float, z: float) -> bool:
	return water_depth_at(x, z) > 0.05


## True in or right beside water (a river, a pond, the shore of a lake): trees and the like should not go here.
## How stony the ground is here (0..1): the stony regions, steep rock and the high rocky ground. Trees stay off it and rocks are scattered on it.
## How cold it is here (0..1). Cold regions (and high ground) are snowy, and their water is frozen.
@export var cold_regions := true
@export var cold_snow := true                          # cold regions are covered in snow
func cold_at(x: float, z: float) -> float:
	if not cold_regions or _n_temp == null:
		return 0.0
	var t := smoothstep(0.6, 0.72, _n_temp.get_noise_2d(x, z) * 0.5 + 0.5)
	if Vector2(x, z).length() < 260.0:
		t = 0.0                                           # the start area stays mild
	return t


## How snowy the land is here (0..1): the cold regions and the high ground above the snow line. Trees wear snow and rain turns to snow here.
func snowy_at(x: float, z: float) -> float:
	var c := cold_at(x, z) if cold_snow else 0.0
	var hh := smoothstep(snow_height - 10.0, snow_height + 4.0, height_at(x, z))
	return maxf(c, hh)


func stone_at(x: float, z: float) -> float:
	var z2 := _n_zone2.get_noise_2d(x, z) * 0.5 + 0.5
	var zone_stone := smoothstep(0.6, 0.72, z2)
	var a := 0.0
	if zone_stone > 0.0:
		a = zone_stone * (0.5 + 0.4 * smoothstep(-0.25, 0.3, _n_mat2.get_noise_2d(x, z)))
	var h := height_at(x, z)
	var gx := (height_at(x + 2.0, z) - height_at(x - 2.0, z)) / 4.0
	var gz := (height_at(x, z + 2.0) - height_at(x, z - 2.0)) / 4.0
	var ny := 1.0 / sqrt(1.0 + gx * gx + gz * gz)
	var rock := maxf(1.0 - smoothstep(rock_slope - 0.1, rock_slope + 0.1, ny), smoothstep(rock_height, rock_height + 8.0, h))
	if materials_enabled:
		a = maxf(a, clampf(_volcano_info(x, z).x * 1.2, 0.0, 1.0))      # ash and black rock round a volcano
	return maxf(a, rock)


func is_wet_at(x: float, z: float, margin: float = 1.5) -> bool:
	if is_camp_at(x, z, 3.0 + margin):
		return true                                     # (no trees in a goblin camp either)
	if not water_enabled:
		return false
	if height_at(x, z) < water_level + 0.7:
		return true
	if highland_ponds_enabled and not is_nan(_highland_surface(x, z, margin)):
		return true
	if cycle_enabled and rivers != null:
		return not is_nan(rivers.surface_at(x, z, margin))
	return false


## Which way a river flows here: (dir x, dir z, speed m/s), zero when not in a river.
func river_flow_at(x: float, z: float) -> Vector3:
	if cycle_enabled and water_enabled and rivers != null:
		return rivers.flow_at(x, z)
	return Vector3.ZERO


## [rivers, ponds] near a spot, for drawing them (water.gd).
func rivers_near(x: float, z: float, radius: float) -> Array:
	var res: Array = [[], []]
	if cycle_enabled and water_enabled and rivers != null:
		res = rivers.near(x, z, radius)
	if highland_ponds_enabled and water_enabled:
		var ps: Array = (res[1] as Array).duplicate()
		var c0x := floori((x - radius) / highland_pond_spacing)
		var c1x := floori((x + radius) / highland_pond_spacing)
		var c0z := floori((z - radius) / highland_pond_spacing)
		var c1z := floori((z + radius) / highland_pond_spacing)
		for i in range(c0x, c1x + 1):
			for j in range(c0z, c1z + 1):
				var p := _highland_pond(i, j)
				if p.z > 0.0:
					ps.append({"x": p.x, "z": p.y, "r": p.z, "level": p.w, "depth": highland_pond_depth, "ring": 4.0, "kind": 0, "drain": float(_hp_drain.get(Vector2i(int(p.x), int(p.y)), 0.0))})
		res = [res[0], ps]
	return res


## A mountain RANGE: a long winding ridge (the line where a slow noise crosses zero), highest along its spine, with peaks and
## saddles along it, joining the separate mountains up into chains. Only exists where a second slow noise says "mountainous".
func _range_height(x: float, z: float) -> float:
	var wx := x + 260.0 * _n_warp.get_noise_2d(x * 0.6, z * 0.6)
	var wz := z + 260.0 * _n_warp.get_noise_2d(x * 0.6 + 555.0, z * 0.6 - 222.0)
	var rn := absf(_n_range.get_noise_2d(wx, wz))
	if rn >= range_width:
		return 0.0
	var dist0 := sqrt(x * x + z * z)
	var far_w := smoothstep(range_clear_radius, range_clear_radius * 1.8, dist0)
	if far_w <= 0.0:
		return 0.0
	var zone := smoothstep(0.45 - range_coverage * 0.9, 0.7 - range_coverage * 0.9, _n_rzone.get_noise_2d(x, z))
	if zone <= 0.0:
		return 0.0
	var t := 1.0 - rn / range_width                              # 1 on the spine, 0 at the foot
	var prof := pow(t, 1.35)
	var peaks := 0.45 + 0.75 * (1.0 - pow(_n_rpeak.get_noise_2d(x, z), 2.0))   # sharp peaks and saddles along the chain
	var lump := 0.85 + 0.3 * (_n_ridge.get_noise_2d(x, z) * 0.5 + 0.5)
	return range_height * prof * peaks * lump * zone * far_w


## The ground height at any world position. Use this to place things on the ground, even in chunks that aren't loaded.
## Includes the ground built up under floating objects. (Safe to call from any thread.)
func height_at(x: float, z: float) -> float:
	var h := _natural_height(x, z)
	if camps_enabled:
		h = _camp_flat(x, z, h)
	var a := _anchors                                   # the list is only ever replaced as a whole, so reading it from threads is safe
	var i := 0
	while i < a.size():
		var bl := a[i + 5]
		var dx := maxf(absf(x - a[i]) - a[i + 2], 0.0)
		var dz := maxf(absf(z - a[i + 1]) - a[i + 3], 0.0)
		if dx < bl and dz < bl:
			var d := sqrt(dx * dx + dz * dz)
			if d < bl:
				var target := a[i + 4]
				if h < target:
					h = lerpf(h, target, 1.0 - smoothstep(0.0, bl, d))   # full height under the object, sloping back to the ground around it
		i += 6
	if _has_edits:
		var ed := _edit_at(x, z)                          # ground the player has dug out or built up
		if ed < 0.0 and h > water_level + 0.3 and water_enabled:
			h = maxf(h + ed, water_level + 0.3)           # digging never opens a pit down below the water, so no ground water floods it
		else:
			h += ed
	return h


# -------------------------
# FLOATING OBJECTS
# -------------------------
## Looks through the scene for objects that have a MeshInstance3D and a CollisionShape3D in the same spot and float above
## the ground, and remembers where to raise the ground. Returns how many it found. Called once at start-up (before any ground
## is built); call rescan_floating_objects() later if you add or move objects while the game is running.
func _scan_anchors() -> int:
	var root := get_tree().current_scene
	if root == null:
		return 0

	# 1. Every visible mesh and every solid collision shape in the scene (enemies, trees, the player and movers are skipped).
	var meshes: Array[AABB] = []
	var shapes: Array[AABB] = []
	for n in root.find_children("*", "Node3D", true, false):
		if n is MeshInstance3D:
			var mi := n as MeshInstance3D
			if mi.mesh == null or not mi.is_visible_in_tree() or _attach_excluded(mi):
				continue
			var mb: AABB = mi.global_transform * mi.get_aabb()
			if mb.size.length() > 0.001:
				meshes.append(mb)
		elif n is CollisionShape3D:
			var cs := n as CollisionShape3D
			if cs.shape == null or cs.disabled or cs.get_parent() is Area3D or _attach_excluded(cs):
				continue
			if cs.shape is WorldBoundaryShape3D or cs.shape is HeightMapShape3D or cs.shape is SeparationRayShape3D:
				continue                                    # the endless floor, other terrain and rays are not "objects"
			var sb := _shape_world_aabb(cs)
			if sb.size.length() > 0.001:
				shapes.append(sb)

	# 2. A collision shape that has a mesh in the same spot makes one object (the box around both).
	var boxes: Array[AABB] = []
	for sb in shapes:
		var merged := sb
		var paired := false
		for mb in meshes:
			if _same_spot(sb, mb):
				merged = merged.merge(mb)
				paired = true
		if paired:
			boxes.append(merged)

	# 3. Pieces of one object (a building made of several shapes) become one box.
	var changed := true
	while changed:
		changed = false
		for i in boxes.size():
			for j in range(i + 1, boxes.size()):
				if boxes[i].grow(0.3).intersects(boxes[j]):
					boxes[i] = boxes[i].merge(boxes[j])
					boxes.remove_at(j)
					changed = true
					break
			if changed:
				break

	# 4. Keep the ones that really float, and remember where to raise the ground.
	var out := PackedFloat32Array()
	var count := 0
	for box in boxes:
		if box.size.x < 0.3 or box.size.z < 0.3 or box.size.y > 300.0 or box.size.x > attach_max_size or box.size.z > attach_max_size:
			continue
		# The raised patch: the object's footprint plus the margin, stretched out to the lines of the ground's own mesh grid.
		# Every triangle that touches the object then has all its corners raised, so none of them slopes away underneath it.
		var x0 := box.position.x - attach_margin
		var x1 := box.end.x + attach_margin
		var z0 := box.position.z - attach_margin
		var z1 := box.end.z + attach_margin
		if attach_snap_to_grid:
			var cell := chunk_size / float(maxi(chunk_resolution, 2))
			var off := fposmod(-chunk_size * 0.5, cell)       # the grid lines sit at off + k * cell
			x0 = floorf((x0 - off) / cell) * cell + off - 0.01
			x1 = ceilf((x1 - off) / cell) * cell + off + 0.01
			z0 = floorf((z0 - off) / cell) * cell + off - 0.01
			z1 = ceilf((z1 - off) / cell) * cell + off + 0.01
		var cx := (x0 + x1) * 0.5
		var cz := (z0 + z1) * 0.5
		var ex := (x1 - x0) * 0.5
		var ez := (z1 - z0) * 0.5
		var bottom := box.position.y
		# The ground is raised if it is below the bottom of the object ANYWHERE under it (so an object resting on the ground on one
		# side but hanging over a dip on the other still gets the dip filled). It is skipped if the ground is already at the bottom
		# everywhere (it is just resting), or if even the highest ground under it is far below (something that SHOULD float).
		var lo_g := INF
		var hi_g := -INF
		for gi in 6:
			for gj in 6:
				var gh := _natural_height(box.position.x + box.size.x * float(gi) / 5.0, box.position.z + box.size.z * float(gj) / 5.0)
				lo_g = minf(lo_g, gh)
				hi_g = maxf(hi_g, gh)
		if bottom - lo_g < attach_min_gap or bottom - hi_g > attach_max_gap:
			continue
		out.append_array(PackedFloat32Array([cx, cz, ex, ez, bottom + attach_embed, maxf(attach_blend, 0.1)]))   # a little way into the object, so the two overlap and no gap is left
		count += 1
	_anchors = out
	return count


## True if a mesh and a collision shape sit in the same spot: they overlap in height, and their footprints overlap by at least
## attach_overlap of the smaller one. (So a huge floor mesh doesn't count as "the same spot" as a small crate.)
func _same_spot(shape_box: AABB, mesh_box: AABB) -> bool:
	var m := 0.3
	if shape_box.position.y > mesh_box.end.y + m or mesh_box.position.y > shape_box.end.y + m:
		return false
	var ox := minf(shape_box.end.x, mesh_box.end.x) - maxf(shape_box.position.x, mesh_box.position.x)
	var oz := minf(shape_box.end.z, mesh_box.end.z) - maxf(shape_box.position.z, mesh_box.position.z)
	if ox <= 0.0 or oz <= 0.0:
		return false
	var smaller := minf(shape_box.size.x * shape_box.size.z, mesh_box.size.x * mesh_box.size.z)
	return ox * oz >= attach_overlap * maxf(smaller, 0.0001)


## The world-space box around one collision shape.
func _shape_world_aabb(cs: CollisionShape3D) -> AABB:
	var sh := cs.shape
	var local := AABB()
	if sh is BoxShape3D:
		var sz := (sh as BoxShape3D).size
		local = AABB(-sz * 0.5, sz)
	elif sh is SphereShape3D:
		var r := (sh as SphereShape3D).radius
		local = AABB(Vector3(-r, -r, -r), Vector3(r, r, r) * 2.0)
	elif sh is CapsuleShape3D:
		var c := sh as CapsuleShape3D
		local = AABB(Vector3(-c.radius, -c.height * 0.5, -c.radius), Vector3(c.radius * 2.0, c.height, c.radius * 2.0))
	elif sh is CylinderShape3D:
		var y := sh as CylinderShape3D
		local = AABB(Vector3(-y.radius, -y.height * 0.5, -y.radius), Vector3(y.radius * 2.0, y.height, y.radius * 2.0))
	else:
		var dm := sh.get_debug_mesh()
		if dm == null:
			return AABB()
		local = dm.get_aabb()
	return cs.global_transform * local


## Things the ground must NOT rise to meet: you, enemies, trees, anything that moves, and the terrain / far ground themselves.
func _attach_excluded(n: Node) -> bool:
	var p := n
	while p != null:
		if p == self or p.is_in_group("player") or p.is_in_group("enemy") or p.is_in_group("no_terrain_attach"):
			return true
		if p.has_method("is_blocked_at") or p.get("far_enabled") != null:   # the tree script and the distant-ground script
			return true
		if p.is_in_group("terrain_attach"):
			return false                                    # forced in, even if it is under a mover
		var low := String(p.name).to_lower()
		if p.is_in_group("tree") or p.is_in_group("trees") or low.contains("tree") or low.contains("sakura"):
			return true
		if p is RigidBody3D or p is CharacterBody3D:        # things that move
			return true
		p = p.get_parent()
	return false


## The world-space box around an object: its visible meshes if it has any, otherwise its collision shapes.
func _node_world_aabb(n: Node) -> AABB:
	var have := false
	var box := AABB()
	var list: Array = n.find_children("*", "GeometryInstance3D", true, false)
	if n is GeometryInstance3D:
		list.append(n)
	for g in list:
		if not (g is MeshInstance3D or g is CSGShape3D):
			continue
		var gi := g as GeometryInstance3D
		if not gi.is_visible_in_tree():
			continue
		var b: AABB = gi.global_transform * gi.get_aabb()
		if b.size.length() < 0.001:
			continue
		box = b if not have else box.merge(b)
		have = true
	if not have:
		for c in n.find_children("*", "CollisionShape3D", true, false):
			var cs := c as CollisionShape3D
			if cs == null or cs.shape == null or cs.disabled:
				continue
			var dm := cs.shape.get_debug_mesh()
			if dm == null:
				continue
			var b2: AABB = cs.global_transform * dm.get_aabb()
			box = b2 if not have else box.merge(b2)
			have = true
	return box if have else AABB()


## Call this after adding or moving floating objects while the game runs: it re-finds them and rebuilds the ground under them.
func rescan_floating_objects() -> int:
	var found := _scan_anchors()
	var a := _anchors
	var i := 0
	while i < a.size():
		var m := a[i + 5] + 1.0
		_rebuild_rect(Rect2(a[i] - a[i + 2] - m, a[i + 1] - a[i + 3] - m, (a[i + 2] + m) * 2.0, (a[i + 3] + m) * 2.0))
		i += 6
	return found


## Throws away the built chunks that overlap this world rectangle (x, z); the normal streaming rebuilds them straight away.
func _rebuild_rect(r: Rect2) -> void:
	for key in _chunks.keys():
		if _jobs.has(key):
			continue
		var cr := Rect2((key.x - 0.5) * chunk_size, (key.y - 0.5) * chunk_size, chunk_size, chunk_size)
		if cr.intersects(r):
			((_chunks[key] as Dictionary)["node"] as Node).queue_free()
			_chunks.erase(key)


## Each square slot of the world (mountain_spacing metres wide) may hold ONE mountain, decided by the seed alone,
## so the same mountain is always in the same place. Returns [x, z, radius, height, kind, cos angle, sin angle, steps]; an empty
## array means no mountain. kind: 0 = peak, 1 = crag, 2 = mesa (flat top, steep walls), 3 = terraced cliffs, 4 = one-sided cliff, 5 = volcano.
func _mountain_at(cell: Vector2i) -> PackedFloat32Array:
	_mtn_mutex.lock()
	if _mtn_cells.has(cell):
		var cached: PackedFloat32Array = _mtn_cells[cell]
		_mtn_mutex.unlock()
		return cached
	_mtn_mutex.unlock()

	var rng := RandomNumberGenerator.new()
	rng.seed = hash(Vector3i(_seed, cell.x, cell.y))
	var res := PackedFloat32Array()
	if rng.randf() < mountain_amount:
		var mx := (cell.x + rng.randf_range(0.25, 0.75)) * mountain_spacing
		var mz := (cell.y + rng.randf_range(0.25, 0.75)) * mountain_spacing
		var radius := mountain_radius * rng.randf_range(0.7, 1.2)
		var v := mountain_height_variation
		var height := mountain_height * rng.randf_range(lerpf(0.8, 0.3, v), lerpf(1.0, 1.35, v))
		var wall_roll := rng.randf()
		var type_roll := rng.randf()
		var angle := rng.randf() * TAU
		var steps := float(rng.randi_range(3, 5))
		var vroll := rng.randf()
		var kind := 0
		if wall_roll < mountain_wall_chance:
			kind = 2 if type_roll < 0.34 else (3 if type_roll < 0.67 else 4)
		else:
			kind = 1 if type_roll < 0.3 else 0
		if vroll < volcano_chance:
			kind = 5
			height = maxf(height * volcano_height_boost, volcano_min_height)
			radius *= 1.1
		if sqrt(mx * mx + mz * mz) > radius + spawn_flat_radius * 2.0:   # never on top of the spawn area
			res = PackedFloat32Array([mx, mz, radius, height, float(kind), cos(angle), sin(angle), steps])
	_mtn_mutex.lock()
	_mtn_cells[cell] = res
	_mtn_mutex.unlock()
	return res


## Volcano influence at a point: x = how much volcanic ash covers the ground, y = how much lava. (0, 0) away from volcanoes.
func _volcano_info(x: float, z: float) -> Vector2:
	if mountain_amount <= 0.0 or volcano_chance <= 0.0:
		return Vector2.ZERO
	var cx := floori(x / mountain_spacing)
	var cz := floori(z / mountain_spacing)
	var best := Vector2.ZERO
	for ox in range(-1, 2):
		for oz in range(-1, 2):
			var m := _mountain_at(Vector2i(cx + ox, cz + oz))
			if m.size() == 0 or int(m[4]) != 5:
				continue
			var d := Vector2(x - m[0], z - m[1]).length() / m[2]
			if d > 1.05:
				continue
			var ash := 1.0 - smoothstep(0.8, 1.02, d)
			var ridge := _n_ridge.get_noise_2d(x, z) * 0.5 + 0.5
			var lava := (1.0 - smoothstep(0.1, 0.16, d))
			lava = maxf(lava, smoothstep(0.62, 0.78, ridge) * (1.0 - smoothstep(0.12, 0.55, d)) * 0.9)
			best = Vector2(maxf(best.x, ash), maxf(best.y, lava))
	return best


## Volcanoes whose cone comes within radius of (x, z): [x, z, crater radius, lava surface height, cone radius].
func volcano_sites_near(x: float, z: float, radius: float) -> Array:
	var out: Array = []
	if mountain_amount <= 0.0 or volcano_chance <= 0.0:
		return out
	var c0 := Vector2i(floori((x - radius) / mountain_spacing) - 1, floori((z - radius) / mountain_spacing) - 1)
	var c1 := Vector2i(floori((x + radius) / mountain_spacing) + 1, floori((z + radius) / mountain_spacing) + 1)
	for i in range(c0.x, c1.x + 1):
		for j in range(c0.y, c1.y + 1):
			var m := _mountain_at(Vector2i(i, j))
			if m.size() == 0 or int(m[4]) != 5:
				continue
			if Vector2(m[0] - x, m[1] - z).length() > radius + m[2]:
				continue
			out.append([m[0], m[1], m[2] * 0.1, height_at(m[0], m[1]) + 1.2, m[2]])
	return out


## 0 in sakura country .. 1 in oak country (with a soft edge between them).
func oak_biome_at(x: float, z: float) -> float:
	if not oak_biome_enabled:
		return 0.0
	var n := _n_biome.get_noise_2d(x, z) * 0.5 + 0.5
	return smoothstep(oak_biome_threshold - 0.04, oak_biome_threshold + 0.04, n)


## Weights: 0 dirt, 1 dry, 2 stone, 3 brown rock, 4 black rock, 5 ash, 6 river bed, 7 lake bed, 8 ocean bed, 9 river shore, 10 lake shore,
## 11 beach, 12 snow, 13 lava. (Grass is whatever is left over.) Only filled in when w is not empty.
static func _wmix(w: PackedFloat32Array, idx: int, a: float) -> void:
	if w.is_empty() or a <= 0.0:
		return
	var k := 1.0 - minf(a, 1.0)
	for i in 14:
		w[i] *= k
	w[idx] += minf(a, 1.0)


## True when a lake (or the sea) lies within `pad` metres of the spot.
func _near_lake(x: float, z: float, pad: float) -> bool:
	var c0x := floori(x / lake_spacing)
	var c0z := floori(z / lake_spacing)
	for i in range(c0x - 1, c0x + 2):
		for j in range(c0z - 1, c0z + 2):
			if _hfrac(_seed + 101, i, j) < lake_chance:
				var rr := lerpf(lake_min_radius, lake_max_radius, _hfrac(_seed + 102, i, j))
				var margin := minf(lake_max_radius * 1.7 + 30.0, lake_spacing * 0.5 - 1.0)
				var lx := float(i) * lake_spacing + margin + (lake_spacing - 2.0 * margin) * _hfrac(_seed + 103, i, j)
				var lz := float(j) * lake_spacing + margin + (lake_spacing - 2.0 * margin) * _hfrac(_seed + 104, i, j)
				var r := rr * 1.4 + pad
				if (x - lx) * (x - lx) + (z - lz) * (z - lz) < r * r:
					return true
	return false


var _water_drawn := true


## True when the water script is in the scene (it is what actually draws the lakes, rivers and sea).
func _water_node_present() -> bool:
	for n in get_tree().root.find_children("*", "Node3D", true, false):
		if n != self and n.get("swim_enabled") != null and n.get("shallow_color") != null:
			return true
	return false


func _ocean_near(x: float, z: float) -> bool:
	for oc in ocean_centres:
		if not oceans_enabled:
			break
		var dx := x - oc.x
		var dz := z - oc.y
		var r := oc.z * 1.45
		if dx * dx + dz * dz < r * r:
			return true
	return false


func _vertex_color(wx: float, wz: float, h: float, ny: float, w: PackedFloat32Array = PackedFloat32Array()) -> Color:
	var patch := _n_patch.get_noise_2d(wx, wz) * 0.5 + 0.5
	var col := grass_color_a.lerp(grass_color_b, patch)
	if oak_biome_enabled:
		col = col.lerp(oak_grass_color.lerp(oak_grass_color.lightened(0.18), patch), oak_biome_at(wx, wz) * 0.85)
	if materials_enabled:
		var m1 := _n_mat1.get_noise_2d(wx, wz)
		var m2 := _n_mat2.get_noise_2d(wx, wz)
		var z1 := _n_zone1.get_noise_2d(wx, wz) * 0.5 + 0.5
		var z2 := _n_zone2.get_noise_2d(wx, wz) * 0.5 + 0.5
		var zone_dry := smoothstep(0.56, 0.68, z1) if dry_plains else 0.0                                  # dry plains
		var zone_dirt := smoothstep(0.56, 0.68, 1.0 - z1)                           # bare earth country
		var zone_stone := smoothstep(0.6, 0.72, z2)                                 # stony country
		var zone_clay := smoothstep(0.66, 0.76, 1.0 - z2) * (1.0 - zone_dirt)       # rare clay flats
		var speck := (patch - 0.5) * 0.08
		var a_dirt := zone_dirt * (0.55 + 0.4 * smoothstep(-0.25, 0.3, m1))         # mostly covered inside its region, grass breaking through
		var a_dry := zone_dry * (0.5 + 0.4 * smoothstep(-0.25, 0.3, -m1))
		var a_grav := zone_stone * (0.5 + 0.4 * smoothstep(-0.25, 0.3, m2))
		var a_clay := zone_clay * 0.8
		col = col.lerp(dirt_color.lightened(speck), a_dirt)                         # bare earth
		_wmix(w, 0, a_dirt)
		col = col.lerp(dry_sand_color.lightened(speck * 0.6), a_dry)                # dry sandy plains
		_wmix(w, 1, a_dry)
		col = col.lerp(gravel_color.lightened(speck * 1.6), a_grav)                 # stony ground
		_wmix(w, 2, a_grav)
		col = col.lerp(clay_color.lightened(speck), a_clay)                         # clay
		_wmix(w, 0, a_clay)
	var wet_w := 0.0
	var ocean := false
	if _water_drawn and sand_amount > 0.0:
		ocean = _ocean_near(wx, wz)
		var sand_w := (1.0 - smoothstep(water_level + 0.1, water_level + 0.8, h)) * sand_amount
		col = col.lerp(sand_color.darkened(0.25 * smoothstep(water_level + 0.2, water_level - 1.0, h)), sand_w)
		_wmix(w, 11 if ocean else 10, sand_w)
		var under := 1.0 - smoothstep(water_level - 1.1, water_level - 0.2, h)        # below the surface: the bottom of the lake or sea
		if h < water_level - 0.15:
			_wmix(w, 8 if ocean else 7, under)
	if cycle_enabled and rivers != null and _water_drawn:
		var rsurf: float = rivers.surface_at(wx, wz, 2.5)
		if not is_nan(rsurf):
			var wet := (1.0 - smoothstep(rsurf + 0.05, rsurf + 0.55, h)) * 0.85
			col = col.lerp(sand_color.darkened(0.3), wet)
			_wmix(w, 9, wet)
			if h < rsurf - 0.15 and h > rsurf - 4.0:                    # no bed where the water would hang over thin air
				_wmix(w, 6, 1.0 - smoothstep(rsurf - 0.9, rsurf - 0.1, h))          # the river bed (only under real water)
			wet_w = 1.0 - smoothstep(rsurf + 1.0, rsurf + 10.0, h)
	var rock_w := 1.0 - smoothstep(rock_slope - 0.1, rock_slope + 0.1, ny)           # steep = rock
	rock_w = maxf(rock_w, smoothstep(rock_height, rock_height + 8.0, h))             # high = rock
	col = col.lerp(rock_color, rock_w)
	_wmix(w, 2, rock_w)
	if not w.is_empty() and rock_w > 0.01:
		_wmix(w, 3, rock_w * smoothstep(0.52, 0.74, _n_ridge.get_noise_2d(wx, wz) * 0.5 + 0.5) * 0.75)   # brown streaks in the grey rock
	var snow_w := 0.0 if mountain_snow else smoothstep(snow_height, snow_height + 6.0, h) * smoothstep(0.45, 0.7, ny)
	col = col.lerp(snow_color, snow_w)
	if cold_snow and cold_regions and _n_temp != null:
		var cold := cold_at(wx, wz)
		if cold > 0.0 and not _ocean_or_wet(h):
			snow_w = maxf(snow_w, cold * 0.92 * (1.0 - rock_w * 0.5))
			col = col.lerp(snow_color, snow_w)
	var snow_out := snow_w
	if _has_edits:
		var dug := -_edit_at(wx, wz)
		if dug > 0.4:                                          # a hole shows what is under the grass: earth, then stone, then dark bedrock
			var sub := smoothstep(0.4, 1.2, dug)
			col = col.lerp(dirt_color.darkened(0.15), sub)
			_wmix(w, 0, sub)
			var deep := smoothstep(3.5, 6.0, dug)
			col = col.lerp(rock_color, deep)
			_wmix(w, 2, deep)
			var bed := smoothstep(max_dig_depth - 3.0, max_dig_depth - 0.5, dug)
			col = col.lerp(Color(0.1, 0.1, 0.12), bed)
			_wmix(w, 4, bed)
	if _tint_k < 1.0:
		col = Color.WHITE.lerp(col, _tint_k)
	var lava_out := 0.0
	if materials_enabled:
		if _water_drawn:
			wet_w = maxf(wet_w, 1.0 - smoothstep(water_level + 1.0, water_level + 9.0, h))
		col = col.lerp(moss_color.lerp(grass_color_a, 0.3), clampf(rock_w * wet_w * 0.75, 0.0, 1.0))   # mossy rock by the water
		var vi := _volcano_info(wx, wz)
		if vi.x > 0.0:
			var ridge2 := _n_ridge.get_noise_2d(wx, wz) * 0.5 + 0.5
			var ashc := ash_color.lerp(Color(0.26, 0.2, 0.18), ridge2 * 0.6)
			col = col.lerp(ashc, vi.x * 0.95)
			_wmix(w, 5, vi.x * 0.95 * (1.0 - ridge2 * 0.5))                          # ash on the lower slopes
			_wmix(w, 4, vi.x * 0.95 * ridge2)                                         # black lava rock on the ridges
			_wmix(w, 3, vi.x * 0.35 * (1.0 - ridge2))                                 # a little brown rock between
			col = col.lerp(Color(1.0, 0.36, 0.06), clampf(vi.y, 0.0, 1.0))             # lava on the crater floor and running down the cone
			lava_out = clampf(vi.y, 0.0, 1.0)
	if not w.is_empty():
		w[12] = snow_out
		w[13] = lava_out
	return Color(col.r, col.g, col.b, 1.0)


func _ocean_or_wet(h: float) -> bool:
	return h < water_level + 0.3


func _any_ground_texture() -> bool:
	for t in [tex_dirt, tex_dry_grass, tex_stone, tex_rock_brown, tex_rock_black, tex_river_bed, tex_lake_bed, tex_ocean_bed, tex_river_shore, tex_lake_shore, tex_beach]:
		if t != null:
			return true
	return false


# -------------------------
# LEVEL OF DETAIL
# -------------------------
## 0 = full detail, 1 = half, 2 = a quarter. d is the distance from the player in chunks.
func _tier_at(d: float) -> int:
	if not lod_enabled:
		return 0
	var full := float(maxi(lod_full_chunks, physics_radius + 1))   # the ground you stand and fight on is always full detail
	if d <= full:
		return 0
	if d <= maxf(float(lod_mid_chunks), full + 1.0):
		return 1
	return 2


func _res_of_tier(tier: int) -> int:
	var res := maxi(chunk_resolution, 2)
	if tier == 1:
		return maxi(res / 2, 2)
	if tier == 2:
		return maxi(res / 4, 2)
	return res


# -------------------------
# BUILDING A CHUNK (the arrays are kept so its mesh can be re-made cheaply when you turn back)
# Runs on a worker thread, so it only reads settings and the noise, and never touches the scene.
# -------------------------
func _generate(key: Vector2i, tier: int) -> Dictionary:
	var res := _res_of_tier(tier)
	var n := res + 1                                    # vertices per side
	var cell := chunk_size / float(res)
	var half := chunk_size * 0.5
	var ox := key.x * chunk_size                        # world position of this chunk's centre
	var oz := key.y * chunk_size

	# Heights on a grid one step bigger on every side, so normals at the chunk edge match the neighbour exactly.
	var pw := n + 2
	var hp := PackedFloat32Array()
	hp.resize(pw * pw)
	for iz in pw:
		for ix in pw:
			hp[iz * pw + ix] = height_at(ox - half + (ix - 1) * cell, oz - half + (iz - 1) * cell)

	var total := n * n + 4 * n                          # the grid, then 4 skirt rows (one per edge)
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	var uvs := PackedVector2Array()
	var hmap := PackedFloat32Array()
	var c0 := PackedByteArray()
	var c1 := PackedByteArray()
	var c2 := PackedByteArray()
	var c3 := PackedByteArray()
	var uv2s := PackedVector2Array()
	var wt := PackedFloat32Array()
	if _splat:
		c0.resize(total * 4)
		c1.resize(total * 4)
		c2.resize(total * 4)
		c3.resize(total * 4)
		uv2s.resize(total)
		wt.resize(14)
	verts.resize(total)
	normals.resize(total)
	colors.resize(total)
	uvs.resize(total)
	hmap.resize(n * n)
	for iz in n:
		for ix in n:
			var i := iz * n + ix
			var p := (iz + 1) * pw + (ix + 1)
			var h := hp[p]
			var lx := -half + ix * cell
			var lz := -half + iz * cell
			var nrm := Vector3(hp[p - 1] - hp[p + 1], 2.0 * cell, hp[p - pw] - hp[p + pw]).normalized()
			verts[i] = Vector3(lx, h, lz)
			normals[i] = nrm
			uvs[i] = Vector2((ox + lx) / grass_tile_meters, (oz + lz) / grass_tile_meters)
			if _splat:
				wt.fill(0.0)
				colors[i] = _vertex_color(ox + lx, oz + lz, h, nrm.y, wt)
				var o4 := i * 4
				var wb := [wt[0], wt[1], wt[2], wt[3], wt[4] + wt[5], wt[6], wt[7], wt[8], wt[9], wt[10], wt[11], 0.0]   # ash shares the black rock
				for q in 12:
					var tgt: PackedByteArray = c0 if q < 3 else (c1 if q < 6 else (c2 if q < 9 else c3))
					tgt[o4 + (q % 3)] = int(clampf(float(wb[q]), 0.0, 1.0) * 255.0 + 0.5)
				uv2s[i] = Vector2(wt[12], wt[13])                              # snow, lava
			else:
				colors[i] = _vertex_color(ox + lx, oz + lz, h, nrm.y)
			hmap[i] = h

	# Skirts: a copy of every edge vertex, hung straight down. They are hidden under the ground, and only show if the
	# neighbouring chunk is built at a different detail level and a thin crack would otherwise open up.
	var depth := skirt_depth + float(tier) * 2.0
	for e in 4:
		for k in n:
			var src := _edge_vertex(e, k, n)
			var di := n * n + e * n + k
			verts[di] = verts[src] + Vector3(0.0, -depth, 0.0)
			normals[di] = normals[src]
			colors[di] = colors[src]
			uvs[di] = uvs[src]
			if _splat:
				for q in 4:
					c0[di * 4 + q] = c0[src * 4 + q]
					c1[di * 4 + q] = c1[src * 4 + q]
					c2[di * 4 + q] = c2[src * 4 + q]
					c3[di * 4 + q] = c3[src * 4 + q]
				uv2s[di] = uv2s[src]

	var indices := _get_indices(res, n)

	return { "verts": verts, "normals": normals, "colors": colors, "uvs": uvs, "indices": indices,
		"c0": c0, "c1": c1, "c2": c2, "c3": c3, "uv2": uv2s, "hmap": hmap, "n": n, "cell": cell, "tier": tier }


## Index of the k-th vertex along an edge of the grid. 0 = top (z min), 1 = bottom, 2 = left (x min), 3 = right.
func _edge_vertex(e: int, k: int, n: int) -> int:
	if e == 0:
		return k
	if e == 1:
		return (n - 1) * n + k
	if e == 2:
		return k * n
	return k * n + (n - 1)


## The triangle list is identical for every chunk of the same detail, so it is built once per detail level and shared.
func _get_indices(res: int, n: int) -> PackedInt32Array:
	_idx_mutex.lock()
	if _indices_cache.has(res):
		var cached: PackedInt32Array = _indices_cache[res]
		_idx_mutex.unlock()
		return cached
	var indices := PackedInt32Array()
	for iz in res:
		for ix in res:
			var a := iz * n + ix
			var b := a + 1
			var c := a + n
			var d := c + 1
			indices.append_array(PackedInt32Array([a, b, c, b, d, c]))
	# Skirt strips, wound both ways so they show from outside whichever side the crack is on.
	var s := n * n
	for e in 4:
		for k in n - 1:
			var a := _edge_vertex(e, k, n)
			var b := _edge_vertex(e, k + 1, n)
			var a2 := s + e * n + k
			var b2 := a2 + 1
			indices.append_array(PackedInt32Array([a, b, b2, a, b2, a2, a, b2, b, a, a2, b2]))
	_indices_cache[res] = indices
	_idx_mutex.unlock()
	return indices


const SNOW_SHADER := """
shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_back;
uniform float cover = 0.0;
uniform float line_high = 70.0;
uniform float line_low = 4.0;
uniform float slope_limit = 0.5;
uniform float water_y = -3.0;
varying vec3 wp;
varying vec3 wn;

float hash21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}
float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash21(i), hash21(i + vec2(1.0, 0.0)), f.x), mix(hash21(i + vec2(0.0, 1.0)), hash21(i + vec2(1.0, 1.0)), f.x), f.y);
}

void vertex() {
	vec3 w = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	wp = w;
	wn = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
	VERTEX += NORMAL * (0.05 + 0.2 * cover);
}

void fragment() {
	float n = vnoise(wp.xz * 0.045) * 0.6 + vnoise(wp.xz * 0.21) * 0.4;
	float line = mix(line_high, line_low, smoothstep(0.0, 1.0, cover));
	float alt = wp.y + (n - 0.5) * 24.0;
	float a = smoothstep(line - 6.0, line + 8.0, alt);
	a *= smoothstep(slope_limit - 0.1, slope_limit + 0.2, wn.y);
	a *= smoothstep(0.0, 0.06, cover) * smoothstep(water_y + 0.3, water_y + 1.0, wp.y);
	float grain = hash21(floor(wp.xz * 6.0));
	ALBEDO = vec3(0.92, 0.94, 0.99) * (0.96 + 0.04 * grain);
	ROUGHNESS = 0.78;
	SPECULAR = 0.35;
	ALPHA = clamp(a * 0.97, 0.0, 1.0);
}
"""


## Called by the weather script: 0 = no snow on the ground, 1 = deep snow. The snow layer is a second pass over the ground that
## is only switched on while there is snow, so it costs nothing in fine weather.
func set_snow_cover(v: float) -> void:
	_snow_cover = clampf(v, 0.0, 1.0)
	if _snow_mat == null or _material == null:
		return
	var eff := maxf(_snow_cover, mountain_snow_cover if mountain_snow else 0.0)
	_snow_mat.set_shader_parameter("cover", eff)
	_snow_mat.set_shader_parameter("line_high", snow_line_high)
	_snow_mat.set_shader_parameter("line_low", snow_line_low)
	_snow_mat.set_shader_parameter("slope_limit", snow_slope_limit)
	_snow_mat.set_shader_parameter("water_y", water_level if water_enabled else -1e5)
	_material.next_pass = _snow_mat if eff > 0.004 else null


func _make_material() -> Material:
	var sh := Shader.new()
	sh.code = SNOW_SHADER
	_snow_mat = ShaderMaterial.new()
	_snow_mat.shader = sh
	if _splat:
		return _make_splat_material()
	var m := StandardMaterial3D.new()
	m.vertex_color_use_as_albedo = true
	m.vertex_color_is_srgb = true
	m.roughness = grass_roughness
	m.albedo_color = Color(grass_brightness, grass_brightness, grass_brightness)
	m.metallic_specular = 0.2
	if grass_texture != null:
		m.albedo_texture = grass_texture
		m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
		m.texture_repeat = true
		m.uv1_triplanar = true                           # painted in world space: lines up across chunks, doesn't stretch on mountains
		m.uv1_world_triplanar = true
		m.uv1_scale = Vector3.ONE / maxf(grass_tile_meters, 0.01)
		m.uv1_triplanar_sharpness = 4.0
		if grass_normal_texture != null:
			m.normal_enabled = true
			m.normal_texture = grass_normal_texture
			m.normal_scale = grass_normal_strength
	return m


const GROUND_SHADER := """
shader_type spatial;
render_mode cull_back;
uniform sampler2D t_grass : source_color, repeat_enable, filter_linear_mipmap_anisotropic, hint_default_white;
uniform sampler2D t_grass_n : hint_normal, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D t_dirt : source_color, repeat_enable, filter_linear_mipmap_anisotropic, hint_default_white;
uniform sampler2D t_dry : source_color, repeat_enable, filter_linear_mipmap_anisotropic, hint_default_white;
uniform sampler2D t_stone : source_color, repeat_enable, filter_linear_mipmap_anisotropic, hint_default_white;
uniform sampler2D t_brown : source_color, repeat_enable, filter_linear_mipmap_anisotropic, hint_default_white;
uniform sampler2D t_black : source_color, repeat_enable, filter_linear_mipmap_anisotropic, hint_default_white;
uniform sampler2D t_rbed : source_color, repeat_enable, filter_linear_mipmap_anisotropic, hint_default_white;
uniform sampler2D t_lbed : source_color, repeat_enable, filter_linear_mipmap_anisotropic, hint_default_white;
uniform sampler2D t_obed : source_color, repeat_enable, filter_linear_mipmap_anisotropic, hint_default_white;
uniform sampler2D t_rshore : source_color, repeat_enable, filter_linear_mipmap_anisotropic, hint_default_white;
uniform sampler2D t_lshore : source_color, repeat_enable, filter_linear_mipmap_anisotropic, hint_default_white;
uniform sampler2D t_beach : source_color, repeat_enable, filter_linear_mipmap_anisotropic, hint_default_white;
uniform float k[13];                 // how much the painted colour tints each layer (1 = layer has no texture)
uniform float grass_tile = 4.0;
uniform float flat_tile = 6.0;
uniform float rock_tile = 9.0;
uniform float brightness = 1.3;
uniform float rough = 1.0;
uniform float has_grass_n = 0.0;
uniform float grass_n_strength = 1.0;
uniform float lava_glow = 1.6;
vec2 lh22(vec2 p) { p = vec2(dot(p, vec2(127.1, 311.7)), dot(p, vec2(269.5, 183.3))); return fract(sin(p) * 43758.5453); }
float lcrack(vec2 p) {
	vec2 i = floor(p); vec2 f = fract(p);
	float d1 = 8.0; float d2 = 8.0;
	for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
		vec2 g = vec2(float(x), float(y));
		float d = length(g + lh22(i + g) - f);
		if (d < d1) { d2 = d1; d1 = d; } else if (d < d2) { d2 = d; }
	}
	return d2 - d1;
}
varying vec3 wpos;
varying vec3 wnrm;
varying vec3 cc0;
varying vec3 cc1;
varying vec3 cc2;
varying vec3 cc3;
varying vec2 sl;

void vertex() {
	wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	wnrm = normalize(mat3(MODEL_MATRIX) * NORMAL);
	cc0 = CUSTOM0.rgb;
	cc1 = CUSTOM1.rgb;
	cc2 = CUSTOM2.rgb;
	cc3 = CUSTOM3.rgb;
	sl = UV2;
}

vec3 tintc(float kk, vec3 paint) {
	if (kk > 1.5) return paint;                              // no texture in this slot: the painted colour
	vec3 chroma = clamp(paint / max(dot(paint, vec3(0.3333)), 0.04), 0.0, 2.5);
	return mix(vec3(1.0), chroma, kk);                       // hue from the paint, brightness from the photo
}
vec3 tri(sampler2D t, vec3 b, float tile) {
	vec3 c = texture(t, wpos.xz / tile).rgb * b.y;           // from above on flat ground, from the sides on slopes: no stretching
	if (b.x > 0.02) c += texture(t, wpos.zy / tile).rgb * b.x;
	if (b.z > 0.02) c += texture(t, wpos.xy / tile).rgb * b.z;
	return c;
}
vec3 flat_s(sampler2D t, vec3 b) {
	return tri(t, b, flat_tile);
}
vec3 rock_s(sampler2D t, vec3 b) {
	return tri(t, b, rock_tile);
}

void fragment() {
	vec3 paint = COLOR.rgb;
	vec3 b = pow(abs(wnrm), vec3(4.0));
	b /= (b.x + b.y + b.z);
	float wsum = cc0.r + cc0.g + cc0.b + cc1.r + cc1.g + cc1.b + cc2.r + cc2.g + cc2.b + cc3.r + cc3.g;
	float norm = 1.0 / max(wsum, 1.0);
	float g = clamp(1.0 - wsum * norm, 0.0, 1.0);
	// grass, sampled at two scales so the repeat does not show
	vec3 gs = texture(t_grass, wpos.xz / grass_tile).rgb * 0.6 + texture(t_grass, wpos.xz / (grass_tile * 2.7) + 0.37).rgb * 0.4;
	vec3 acc = g * gs * mix(vec3(1.0), paint, k[0]);
	float lum_black = 0.5;
	if (cc0.r > 0.01) acc += cc0.r * norm * flat_s(t_dirt, b) * tintc(k[1], paint);
	if (cc0.g > 0.01) acc += cc0.g * norm * flat_s(t_dry, b) * tintc(k[2], paint);
	if (cc0.b > 0.01) acc += cc0.b * norm * rock_s(t_stone, b) * tintc(k[3], paint);
	if (cc1.r > 0.01) acc += cc1.r * norm * rock_s(t_brown, b) * tintc(k[4], paint);
	if (cc1.g > 0.01) {
		vec3 bl = rock_s(t_black, b);
		lum_black = dot(bl, vec3(0.33));
		acc += cc1.g * norm * bl * tintc(k[5], paint);
	}
	if (cc1.b > 0.01) acc += cc1.b * norm * flat_s(t_rbed, b) * tintc(k[6], paint);
	if (cc2.r > 0.01) acc += cc2.r * norm * flat_s(t_lbed, b) * tintc(k[7], paint);
	if (cc2.g > 0.01) acc += cc2.g * norm * flat_s(t_obed, b) * tintc(k[8], paint);
	if (cc2.b > 0.01) acc += cc2.b * norm * flat_s(t_rshore, b) * tintc(k[9], paint);
	if (cc3.r > 0.01) acc += cc3.r * norm * flat_s(t_lshore, b) * tintc(k[10], paint);
	if (cc3.g > 0.01) acc += cc3.g * norm * flat_s(t_beach, b) * tintc(k[11], paint);
	vec3 alb = acc;
	alb = mix(alb, paint, sl.x);                            // snow stays the painted white
	alb *= brightness;
	float lava = sl.y;
	float lv = 0.0;
	if (lava > 0.01) {
		float cr = lcrack(wpos.xz * 0.35 + TIME * 0.01);
		float cr2 = lcrack(wpos.xz * 0.9 - TIME * 0.015);
		lv = clamp((1.0 - smoothstep(0.0, 0.2, cr)) + (1.0 - smoothstep(0.0, 0.12, cr2)) * 0.5, 0.0, 1.0);
		lv *= smoothstep(0.05, 0.6, lava);                    // thin out toward the edge of the lava
	}
	alb = mix(alb, vec3(0.05, 0.03, 0.025) * (0.8 + 0.4 * lv), lava * 0.9);
	ALBEDO = alb;
	ROUGHNESS = rough;
	SPECULAR = 0.2;
	EMISSION = mix(vec3(1.0, 0.2, 0.03), vec3(1.0, 0.75, 0.25), lv * lv) * lv * lava * lava_glow * 2.4 + vec3(1.0, 0.3, 0.05) * lava * lava * 0.25;
	if (has_grass_n > 0.5 && g > 0.1) {
		NORMAL_MAP = texture(t_grass_n, wpos.xz / grass_tile).rgb;
		NORMAL_MAP_DEPTH = grass_n_strength * g;
	}
}
"""

func _make_splat_material() -> Material:
	var sh := Shader.new()
	sh.code = GROUND_SHADER
	var m := ShaderMaterial.new()
	m.shader = sh
	var slots := [["t_grass", grass_texture], ["t_dirt", tex_dirt], ["t_dry", tex_dry_grass], ["t_stone", tex_stone], ["t_brown", tex_rock_brown],
		["t_black", tex_rock_black], ["t_rbed", tex_river_bed], ["t_lbed", tex_lake_bed], ["t_obed", tex_ocean_bed],
		["t_rshore", tex_river_shore], ["t_lshore", tex_lake_shore], ["t_beach", tex_beach]]
	var ks := PackedFloat32Array()
	ks.resize(13)
	ks.fill(2.0)
	for i in slots.size():
		var tx = slots[i][1]
		if tx != null:
			m.set_shader_parameter(slots[i][0], tx)
			ks[i] = grass_color_strength if i == 0 else ground_tint_strength
	m.set_shader_parameter("k", ks)
	m.set_shader_parameter("grass_tile", grass_tile_meters)
	m.set_shader_parameter("flat_tile", ground_tile_meters)
	m.set_shader_parameter("rock_tile", rock_tile_meters)
	m.set_shader_parameter("brightness", grass_brightness)
	m.set_shader_parameter("rough", grass_roughness)
	m.set_shader_parameter("lava_glow", lava_glow)
	if grass_normal_texture != null:
		m.set_shader_parameter("t_grass_n", grass_normal_texture)
		m.set_shader_parameter("has_grass_n", 1.0)
		m.set_shader_parameter("grass_n_strength", grass_normal_strength)
	return m


# -------------------------
# WORKER THREADS
# -------------------------
## Runs on a worker thread: works out one chunk's ground and leaves it in _results for the main thread to pick up.
func _job(key: Vector2i, tier: int) -> void:
	var data := _generate(key, tier)
	_res_mutex.lock()
	_results[key] = data
	_res_mutex.unlock()


## Starts new chunks on worker threads (up to max_jobs at a time): first the chunks you need now, then chunks that
## should change detail level, then the ground behind you.
func _dispatch_jobs() -> void:
	while _jobs.size() < max_jobs:
		var key := Vector2i.ZERO
		var found := false
		var regen := false

		while _queue.size() > 0 and not found:
			var k: Vector2i = _queue.pop_back()
			if not _chunks.has(k) and not _jobs.has(k):
				key = k
				found = true
		while not found and _regen_queue.size() > 0:
			var rk: Vector2i = _regen_queue.pop_back()
			var rc = _chunks.get(rk)
			if rc != null and not _jobs.has(rk) and int(rc["data"]["tier"]) != _tier_at((rk - _centre_chunk).length()):
				key = rk
				found = true
				regen = true
		while not found and pregenerate_behind and _bg_queue.size() > 0:
			var bk: Vector2i = _bg_queue.pop_back()
			if not _chunks.has(bk) and not _jobs.has(bk):
				key = bk
				found = true
		if not found:
			return

		var tier := _tier_at((key - _centre_chunk).length())
		var id := WorkerThreadPool.add_task(_job.bind(key, tier), false, "terrain chunk")
		_jobs[key] = { "id": id, "regen": regen }


## Picks up chunks the threads have finished and turns them into meshes and collision (a few per frame).
func _collect_jobs(budget: int) -> void:
	var done := 0
	for key in _jobs.keys():
		if done >= budget:
			return
		var j: Dictionary = _jobs[key]
		var id := int(j["id"])
		if not WorkerThreadPool.is_task_completed(id):
			continue
		WorkerThreadPool.wait_for_task_completion(id)
		_jobs.erase(key)
		_res_mutex.lock()
		var data = _results.get(key)
		_results.erase(key)
		_res_mutex.unlock()
		if data == null:
			continue
		_install(key, data, bool(j["regen"]))
		done += 1


func _install(key: Vector2i, data: Dictionary, regen: bool) -> void:
	var now := Time.get_ticks_msec() / 1000.0

	if regen:
		# A chunk that changed detail level: swap its mesh and collision in place, so no hole appears.
		var c = _chunks.get(key)
		if c == null:
			return
		c["data"] = data
		var rnode: Node3D = c["node"]
		if c["mesh"] != null:
			var old := c["mesh"] as MeshInstance3D
			var was_visible := old.visible
			old.queue_free()
			c["mesh"] = null
			if was_visible:
				c["mesh"] = _make_mesh_node(data, rnode)
		if c["body"] != null:
			(c["body"] as Node).queue_free()
			c["body"] = _make_body_node(data, rnode)
		_sync_chunk(key, now)
		return

	if _chunks.has(key):
		return
	if now - float(_data_time.get(key, -1e9)) > unload_delay:
		return                                          # you've moved on, this chunk isn't needed any more
	var nnode := Node3D.new()
	nnode.name = "Chunk_%d_%d" % [key.x, key.y]
	nnode.position = Vector3(key.x * chunk_size, 0.0, key.y * chunk_size)
	add_child(nnode)
	_chunks[key] = { "node": nnode, "data": data, "mesh": null, "body": null }
	_sync_chunk(key, now)


# -------------------------
# WHICH CHUNKS ARE NEEDED
# -------------------------
func _focus_position() -> Vector3:
	if player and is_instance_valid(player):
		return player.global_position
	var p := get_tree().get_first_node_in_group("player") as Node3D
	if p == null and get_tree().current_scene:
		p = get_tree().current_scene.find_child("Player", true, false) as Node3D
	if p:
		player = p
		return p.global_position
	var cam := get_viewport().get_camera_3d()
	return cam.global_position if cam else Vector3.ZERO


func _chunk_of(pos: Vector3) -> Vector2i:
	return Vector2i(roundi(pos.x / chunk_size), roundi(pos.z / chunk_size))


## True once the ground under this position has its collision loaded (used to hold new enemies until they have floor).
func has_collision_at(pos: Vector3) -> bool:
	var key := _chunk_of(pos)
	return _chunks.has(key) and (_chunks[key] as Dictionary)["body"] != null


## True while this position's chunk has its mesh showing (false once the chunk has disappeared from view).
func is_drawn_at(pos: Vector3) -> bool:
	var c = _chunks.get(_chunk_of(pos))
	return c != null and c["mesh"] != null and (c["mesh"] as MeshInstance3D).visible


func _sort_far_first(arr: Array[Vector2i], c: Vector2i) -> void:
	# Furthest first, so pop_back() always gives the chunk closest to the player.
	arr.sort_custom(func(a: Vector2i, b: Vector2i) -> bool:
		return (a - c).length_squared() > (b - c).length_squared())


## Works out which chunks need to be drawn (close to you, or inside the camera's view) and which need collision
## (around you and around anything in the "keep physics" groups), queues what is missing, and trims the rest.
## Chunks that leave the view are only HIDDEN at first, and their built ground is kept, so turning around is instant.
# PERFORMANCE: the chunk check loops over hundreds of chunks. While you stand still (or barely move and turn) and nothing that
# keeps ground alive has changed chunk, it only runs about once a second instead of four times a second.
var _gu_pos := Vector3(1e9, 0.0, 0.0)
var _gu_dir := Vector3.ZERO
var _gu_time := -1e9
var _gu_sig := 0


func _chunk_update_needed() -> bool:
	var now := Time.get_ticks_msec() / 1000.0
	var fp := _focus_position()
	var cam := get_viewport().get_camera_3d()
	var dir := -cam.global_transform.basis.z if cam else Vector3.ZERO
	var sig := 0
	for group_name in keep_physics_around_groups:
		for node in get_tree().get_nodes_in_group(group_name):
			if node is Node3D:
				var ec := _chunk_of((node as Node3D).global_position)
				sig = sig * 31 + ec.x * 7919 + ec.y
	var same := now - _gu_time < 1.0 and fp.distance_squared_to(_gu_pos) < 4.0 and dir.dot(_gu_dir) > 0.9997 and sig == _gu_sig
	if same:
		return false
	_gu_time = now
	_gu_pos = fp
	_gu_dir = dir
	_gu_sig = sig
	return true


func _update_chunks() -> void:
	var c := _chunk_of(_focus_position())
	_centre_chunk = c
	var cam := get_viewport().get_camera_3d()
	var planes: Array = []
	if load_only_in_view and cam:
		planes = cam.get_frustum()
	var sphere := chunk_size * 0.7071 * maxf(view_margin, 1.0)    # a ball around the chunk that must touch the view
	var now := Time.get_ticks_msec() / 1000.0
	var needed := {}      # must exist now: in view, or needed for collision
	var behind := {}      # inside the render circle but out of view: built quietly in the background

	# Drawing: close to you, or inside the camera's view.
	var r := render_distance
	var rd := r + maxi(data_keep_extra, 0)
	var near_r := always_load_radius
	for dx in range(-rd, rd + 1):
		for dz in range(-rd, rd + 1):
			var dist2 := dx * dx + dz * dz
			if dist2 > rd * rd:
				continue
			var key := Vector2i(c.x + dx, c.y + dz)
			_data_time[key] = now
			if dist2 > r * r:
				continue
			var wanted := true
			if planes.size() > 0 and dist2 > near_r * near_r:
				var centre := Vector3(key.x * chunk_size, mountain_height * 0.4, key.y * chunk_size)
				for pl in planes:
					if (pl as Plane).distance_to(centre) > sphere + mountain_height * 0.8:   # outside one side of the view (the extra covers tall mountains)
						wanted = false
						break
			if wanted:
				_vis_time[key] = now
				needed[key] = true
			else:
				behind[key] = true

	# Collision: around the player, even behind you.
	var pr := physics_radius
	for dx in range(-pr, pr + 1):
		for dz in range(-pr, pr + 1):
			if dx * dx + dz * dz > pr * pr:
				continue
			var key := Vector2i(c.x + dx, c.y + dz)
			_phys_time[key] = now
			_data_time[key] = now
			needed[key] = true

	# Collision around anything else that keeps happening (enemies and so on), wherever it is.
	for group_name in keep_physics_around_groups:
		for node in get_tree().get_nodes_in_group(group_name):
			if node is Node3D:
				var ec := _chunk_of((node as Node3D).global_position)
				for dx in range(-1, 2):
					for dz in range(-1, 2):
						var key := Vector2i(ec.x + dx, ec.y + dz)
						_phys_time[key] = now
						_data_time[key] = now
						needed[key] = true

	_queue.clear()
	_bg_queue.clear()
	_mesh_queue.clear()
	for key in needed.keys():
		if not _chunks.has(key) and not _jobs.has(key):
			_queue.append(key)
	if pregenerate_behind:
		for key in behind.keys():
			if not _chunks.has(key) and not _jobs.has(key) and not needed.has(key):
				_bg_queue.append(key)
	_sort_far_first(_queue, c)
	_sort_far_first(_bg_queue, c)

	for key in _chunks.keys():
		_sync_chunk(key, now)
	_sort_far_first(_mesh_queue, c)

	# Chunks that are now at the wrong detail level for their distance get re-built (a little gap before going coarser,
	# so a chunk right on a boundary doesn't flip back and forth).
	_regen_queue.clear()
	if lod_enabled:
		for key: Vector2i in _chunks.keys():
			if _jobs.has(key):
				continue
			var data: Dictionary = (_chunks[key] as Dictionary)["data"]
			var d: float = (key - c).length()
			var want: int = _tier_at(d)
			var have: int = int(data["tier"])
			if want < have or (want > have and _tier_at(d - 2.0) >= want):
				_regen_queue.append(key)
		_sort_far_first(_regen_queue, c)


## Makes or re-shows chunk meshes a few at a time, nearest first, so turning around never causes one big hitch.
func _build_meshes(budget: int) -> void:
	var now := Time.get_ticks_msec() / 1000.0
	while budget > 0 and _mesh_queue.size() > 0:
		var key: Vector2i = _mesh_queue.pop_back()
		var c = _chunks.get(key)
		if c == null or c["mesh"] != null:
			continue
		if now - float(_vis_time.get(key, -1e9)) <= unload_delay:
			c["mesh"] = _make_mesh_node(c["data"], c["node"])
			budget -= 1


## Builds a chunk straight away on the main thread. Only used at start-up, to fill the ground around you before frame 1.
func _spawn(key: Vector2i, immediate := false) -> void:
	var node := Node3D.new()
	node.name = "Chunk_%d_%d" % [key.x, key.y]
	node.position = Vector3(key.x * chunk_size, 0.0, key.y * chunk_size)
	add_child(node)
	var tier := _tier_at((key - _centre_chunk).length())
	_chunks[key] = { "node": node, "data": _generate(key, tier), "mesh": null, "body": null }
	_sync_chunk(key, Time.get_ticks_msec() / 1000.0, immediate)


## Gives a chunk the parts it needs right now: a mesh while it's wanted for drawing, a collision body while it's wanted
## for physics. A mesh that is no longer wanted is first just hidden (cheap to bring back), and only freed after
## mesh_free_delay seconds, or when the chunk is too far away to be worth keeping at all.
func _sync_chunk(key: Vector2i, now: float, immediate := false) -> void:
	var c: Dictionary = _chunks[key]
	var keep := now - float(_data_time.get(key, -1e9)) <= unload_delay
	if not keep:
		(c["node"] as Node).queue_free()                  # takes its mesh and collision with it
		_chunks.erase(key)
		_vis_time.erase(key)
		_phys_time.erase(key)
		_data_time.erase(key)
		return

	var vis_age := now - float(_vis_time.get(key, -1e9))
	if vis_age <= unload_delay:
		if c["mesh"] == null:
			if immediate:
				c["mesh"] = _make_mesh_node(c["data"], c["node"])
			else:
				_mesh_queue.append(key)
		elif not (c["mesh"] as MeshInstance3D).visible:
			(c["mesh"] as MeshInstance3D).visible = true
	elif c["mesh"] != null:
		if vis_age > mesh_free_delay:
			(c["mesh"] as Node).queue_free()
			c["mesh"] = null
		else:
			(c["mesh"] as MeshInstance3D).visible = false

	var want_body := now - float(_phys_time.get(key, -1e9)) <= unload_delay
	if want_body and c["body"] == null:
		c["body"] = _make_body_node(c["data"], c["node"])
	elif not want_body and c["body"] != null:
		(c["body"] as Node).queue_free()
		c["body"] = null


func _make_mesh_node(data: Dictionary, parent: Node3D) -> MeshInstance3D:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = data["verts"]
	arrays[Mesh.ARRAY_NORMAL] = data["normals"]
	arrays[Mesh.ARRAY_COLOR] = data["colors"]
	arrays[Mesh.ARRAY_TEX_UV] = data["uvs"]
	arrays[Mesh.ARRAY_INDEX] = data["indices"]
	var mesh := ArrayMesh.new()
	if _splat and not (data["c0"] as PackedByteArray).is_empty():
		arrays[Mesh.ARRAY_CUSTOM0] = data["c0"]
		arrays[Mesh.ARRAY_CUSTOM1] = data["c1"]
		arrays[Mesh.ARRAY_CUSTOM2] = data["c2"]
		arrays[Mesh.ARRAY_CUSTOM3] = data["c3"]
		arrays[Mesh.ARRAY_TEX_UV2] = data["uv2"]
		var fl: int = (Mesh.ARRAY_CUSTOM_RGBA8_UNORM << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT) | (Mesh.ARRAY_CUSTOM_RGBA8_UNORM << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT) | (Mesh.ARRAY_CUSTOM_RGBA8_UNORM << Mesh.ARRAY_FORMAT_CUSTOM2_SHIFT) | (Mesh.ARRAY_CUSTOM_RGBA8_UNORM << Mesh.ARRAY_FORMAT_CUSTOM3_SHIFT)
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, fl)
	else:
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, _material)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	# PERFORMANCE: distant (lower-detail) ground doesn't cast shadows. It's far away so you can't tell, but the sun's shadow
	# pass no longer has to draw it.
	if not far_chunks_cast_shadows and int(data.get("tier", 0)) >= 1:
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)
	return mi


func _make_body_node(data: Dictionary, parent: Node3D) -> StaticBody3D:
	var shape := HeightMapShape3D.new()
	shape.map_width = data["n"]
	shape.map_depth = data["n"]
	shape.map_data = data["hmap"]
	var cs := CollisionShape3D.new()
	cs.shape = shape
	cs.scale = Vector3(data["cell"], 1.0, data["cell"])  # the height map is one metre per cell, so stretch it to the chunk
	var body := StaticBody3D.new()
	body.add_child(cs)
	parent.add_child(body)
	return body


# -------------------------
# GOBLIN CAMP SITES (flat clearings; goblin_camps.gd puts the camps on them)
# -------------------------
## Where a camp WOULD go in this square, from the seed alone: [x, z, flat radius, kind (0 small, 1 medium, 2 large), yaw], or empty.
func _camp_candidate(c: Vector2i, attempt: int = 0) -> PackedFloat32Array:
	var sd := _seed + 501
	if _hfrac(sd, c.x, c.y) > camp_chance:
		return PackedFloat32Array()
	var ao := attempt * 17
	var x := (float(c.x) + 0.15 + 0.7 * _hfrac(sd + 1 + ao, c.x, c.y)) * camp_cell_size
	var z := (float(c.y) + 0.15 + 0.7 * _hfrac(sd + 2 + ao, c.x, c.y)) * camp_cell_size
	if Vector2(x, z).length() < camp_start_clear:
		return PackedFloat32Array()
	var k := _hfrac(sd + 3, c.x, c.y)
	var kind := 0 if k < 0.4 else (1 if k < 0.8 else 2)
	var r := 19.0 if kind == 0 else (24.0 if kind == 1 else 29.0)
	return PackedFloat32Array([x, z, r, float(kind), _hfrac(sd + 4, c.x, c.y) * TAU])


## The checked camp for a square: [x, z, ground height, flat radius, kind, yaw] or empty (the ground there is too steep, wet, or by a river).
func camp_site(c: Vector2i) -> PackedFloat32Array:
	_camp_mtx.lock()
	if _camp_cache.has(c):
		var cached: PackedFloat32Array = _camp_cache[c]
		_camp_mtx.unlock()
		return cached
	var res := PackedFloat32Array()
	var base := _camp_candidate(c)
	for attempt in (8 if base.size() > 0 else 0):
		var cd := _camp_candidate(c, attempt)
		if cd.size() == 0:
			continue
		var x := cd[0]
		var z := cd[1]
		var r := cd[2]
		var hs := PackedFloat32Array()
		hs.append(_hydro_height(x, z))
		for i in 8:
			var a := TAU * float(i) / 8.0
			hs.append(_hydro_height(x + cos(a) * r * 0.5, z + sin(a) * r * 0.5))
			hs.append(_hydro_height(x + cos(a) * r, z + sin(a) * r))
		var lo := 1e9
		var hi := -1e9
		var sum := 0.0
		for v in hs:
			lo = minf(lo, v)
			hi = maxf(hi, v)
			sum += v
		var mean := sum / float(hs.size())
		var ok := lo > water_level + 1.5 and hi < 75.0 and hi - lo < 10.0
		if ok and cycle_enabled and rivers != null:
			ok = not rivers.near_river(x, z, r + 8.0)
		if ok:
			res = PackedFloat32Array([x, z, mean, r, cd[3], cd[4]])
			break
	_camp_cache[c] = res
	_camp_mtx.unlock()
	return res


## Camps (as camp_site arrays) whose flat ground comes within radius of (x, z).
func camp_sites_near(x: float, z: float, radius: float) -> Array:
	var out: Array = []
	if not camps_enabled:
		return out
	var c0 := Vector2i(floori((x - radius) / camp_cell_size), floori((z - radius) / camp_cell_size))
	var c1 := Vector2i(floori((x + radius) / camp_cell_size), floori((z + radius) / camp_cell_size))
	for i in range(c0.x, c1.x + 1):
		for j in range(c0.y, c1.y + 1):
			if _camp_candidate(Vector2i(i, j)).size() == 0:
				continue
			var cx := clampf(x, float(i) * camp_cell_size, float(i + 1) * camp_cell_size)
			var cz := clampf(z, float(j) * camp_cell_size, float(j + 1) * camp_cell_size)
			if Vector2(cx - x, cz - z).length() > radius + 30.0:
				continue
			var st := camp_site(Vector2i(i, j))
			if st.size() > 0:
				out.append(st)
	return out


## Pulls the ground flat inside a camp clearing and blends it back into the land around it.
func _camp_flat(x: float, z: float, h: float) -> float:
	var c := Vector2i(floori(x / camp_cell_size), floori(z / camp_cell_size))
	if _camp_candidate(c).size() == 0:
		return h
	var st := camp_site(c)
	if st.size() == 0:
		return h
	var d := Vector2(x - st[0], z - st[1]).length()
	if d > st[3] + 18.0:
		return h
	return lerpf(st[2], h, smoothstep(st[3], st[3] + 18.0, d))


## True inside a camp clearing (plus a margin).
func is_camp_at(x: float, z: float, margin: float = 0.0) -> bool:
	if not camps_enabled:
		return false
	var c := Vector2i(floori(x / camp_cell_size), floori(z / camp_cell_size))
	if _camp_candidate(c).size() == 0:
		return false
	var st := camp_site(c)
	return st.size() > 0 and Vector2(x - st[0], z - st[1]).length() <= st[3] + margin


# -------------------------
# THE WATER CYCLE: snowmelt rivers and springs that run downhill into lakes and ponds
# -------------------------
## Every river starts at a spring (on hills and plains) or as snowmelt on a big mountain, runs down the steepest way, and ends in a
## lake or the sea, or in a pond of its own where the ground has no lower way out. Where the ground drops away in a cliff the
## river falls over it (a waterfall). Rivers are worked out once per 600 m cell, remembered, and cut into the ground heights.
class RiverNet extends RefCounted:
	const S := 12                                       # floats per segment: ax az bx bz bed_a bed_b hw_a hw_b surf_a surf_b river_id steep
	const HC := 64.0                                    # size of the lookup squares (metres)
	var T: Node
	var sd := 0
	var wl := -3.0
	var cell := 600.0
	var step := 16.0
	var max_steps := 150
	var reg := 5
	var spawn_clear := 110.0
	var snow_h := 40.0
	var spring_min_h := 3.0
	var spring_chance := 0.5
	var width_scale := 1.0
	var fall_height := 4.5
	var rapid_gradient := 0.12
	var main_tid := 0
	var main_blocking := true                           # until the world has started, the main thread waits for rivers instead of skipping them
	var mtx := Mutex.new()
	var done_cells := {}
	var done_regions := {}
	var queued := {}
	var seg := PackedFloat32Array()
	var shash := {}
	var rivers: Array = []
	var ponds: Array = []
	var phash := {}
	var noise := FastNoiseLite.new()


	func setup(t: Node, seed_v: int) -> void:
		T = t
		sd = seed_v
		wl = float(t.get("water_level"))
		cell = float(t.get("cycle_cell_size"))
		max_steps = int(t.get("cycle_max_length")) / int(step)
		snow_h = float(t.get("cycle_snow_source_height"))
		spring_chance = float(t.get("cycle_spring_chance"))
		spring_min_h = float(t.get("cycle_spring_min_height"))
		width_scale = float(t.get("cycle_river_width"))
		fall_height = float(t.get("cycle_fall_height"))
		rapid_gradient = float(t.get("cycle_rapid_gradient"))
		spawn_clear = float(t.get("spawn_flat_radius")) * 2.5 + 10.0
		reg = int(ceil(float(max_steps) * step / cell)) + 1
		main_tid = OS.get_thread_caller_id()
		noise.seed = seed_v + 4242
		noise.frequency = 1.0 / 260.0
		noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH


	func _hk(cx: int, cz: int) -> int:
		return (cx << 32) ^ (cz & 0xFFFFFFFF)


	func _hh(p: Vector2) -> float:
		return float(T.call("_hydro_height", p.x, p.y))


	# ---- building the rivers ----
	func _ensure_region_locked(x: float, z: float) -> void:
		var rc := Vector2i(floori(x / cell), floori(z / cell))
		if done_regions.has(rc):
			return
		for i in range(rc.x - reg, rc.x + reg + 1):
			for j in range(rc.y - reg, rc.y + reg + 1):
				var c := Vector2i(i, j)
				if not done_cells.has(c):
					done_cells[c] = true
					_make_source(c)
		done_regions[rc] = true


	func _make_source(c: Vector2i) -> void:
		var ox := float(c.x) * cell
		var oz := float(c.y) * cell
		var n := 8
		var best_h := -1e9
		var bp := Vector2.ZERO
		for i in n:
			for j in n:
				var p := Vector2(ox + (float(i) + 0.5) * cell / float(n), oz + (float(j) + 0.5) * cell / float(n))
				var h := _hh(p)
				if h > best_h:
					best_h = h
					bp = p
		if best_h < wl + 2.5 or bp.length() < spawn_clear:
			return
		var roll := float(T.call("_hfrac", sd + 301, c.x, c.y))
		var kind := 1                                    # 1 = spring, 0 = snowmelt
		if best_h >= snow_h:
			kind = 0
			if roll > 0.9:
				return
		else:
			if best_h < spring_min_h or roll > spring_chance:
				return
		var start_h := best_h * 0.72 if kind == 0 else best_h - 0.6
		var tr := _trace(bp, start_h)
		if tr["pts"].size() < 6:
			return
		_build(tr, kind, c)


	func _trace(p0: Vector2, rec_below: float) -> Dictionary:
		var pts := PackedVector2Array()
		var gh := PackedFloat32Array()
		var p := p0
		var dir := Vector2.ZERO
		var hmin := 1e9
		var stuck := 0
		var reached := false
		var recording := false
		for i in max_steps + 60:
			if p.length() < spawn_clear:
				break
			var h := _hh(p)
			if not recording and h <= rec_below:
				recording = true
			if recording:
				pts.append(p)
				gh.append(h)
				if h < wl + 0.5:
					reached = true
					break
				if pts.size() >= max_steps:
					break
				if h < hmin - 0.04:
					hmin = h
					stuck = 0
				else:
					stuck += 1
					if stuck > 24:
						break
			elif h < wl + 0.5:
				break
			var e := 9.0
			var g := Vector2(_hh(p + Vector2(e, 0.0)) - _hh(p - Vector2(e, 0.0)), _hh(p + Vector2(0.0, e)) - _hh(p - Vector2(0.0, e)))
			var want := dir
			if g.length() > 0.02:
				want = -g.normalized()
			elif want == Vector2.ZERO:
				want = Vector2.from_angle(float(T.call("_hfrac", sd + 302, int(p0.x), int(p0.y))) * TAU)
			want = want.rotated(noise.get_noise_2d(p.x, p.y) * 0.6)
			dir = (dir * 0.55 + want * 0.45).normalized() if dir != Vector2.ZERO else want
			p += dir * step
		return {"pts": pts, "gh": gh, "reached": reached}


	## Turns a traced path into a river. The path is cut into 4 m pieces and given a surface height: where the ground is gently
	## sloped the water follows it (rapids); where it is steep the river runs level over a lip and drops to the natural level in a
	## waterfall, with a deeper, wider plunge pool at the foot. The ground in the channel is raised or cut to match.
	func _build(tr: Dictionary, kind: int, c: Vector2i) -> void:
		var path: PackedVector2Array = tr["pts"]
		var reached: bool = tr["reached"]
		var r1 := float(T.call("_hfrac", sd + 303, c.x, c.y))
		var hw0 := (0.9 if kind == 1 else 1.4) * width_scale
		var hw1 := lerpf(3.4, 5.6, r1) * width_scale
		var ds := 4.0
		var cum := PackedFloat32Array([0.0])
		for i in range(1, path.size()):
			cum.append(cum[i - 1] + path[i].distance_to(path[i - 1]))
		var total: float = cum[cum.size() - 1]
		var m := int(total / ds) + 1
		if m < 6:
			return
		var xs := PackedFloat32Array()
		var zs := PackedFloat32Array()
		var surfs := PackedFloat32Array()
		var wds := PackedFloat32Array()
		var hws := PackedFloat32Array()
		var foots: Array = []
		var n_prev := 1e9
		var s_prev := 1e9
		var seg_i := 0
		var ended_in_water := false
		for k in m:
			var d := float(k) * ds
			while seg_i < path.size() - 2 and cum[seg_i + 1] < d:
				seg_i += 1
			var span := maxf(cum[seg_i + 1] - cum[seg_i], 0.001)
			var pos := path[seg_i].lerp(path[seg_i + 1], clampf((d - cum[seg_i]) / span, 0.0, 1.0))
			var g := _hh(pos)
			var f := float(k) / float(maxi(m - 1, 1))
			var wd := lerpf(0.6, 1.6, pow(f, 0.7))
			var hw := lerpf(hw0, hw1, pow(f, 0.6))
			var in_water := g < wl + 0.5
			var nk := minf(n_prev - 0.01, g - 0.8)
			if in_water:
				nk = wl
			nk = maxf(nk, wl)
			if g - nk > 9.0 and k > 2:
				break
			n_prev = nk
			var sk := nk if s_prev > 1e8 else maxf(nk, s_prev - rapid_gradient * ds)
			if s_prev < 1e8 and sk - nk > fall_height and xs.size() > 0:
				# the river runs out level over a lip and drops to the natural level
				var drop := surfs[surfs.size() - 1] - nk
				var lip := Vector2(xs[xs.size() - 1], zs[zs.size() - 1])
				var dirv := (pos - lip).normalized()
				var run := clampf(drop * 0.34, 1.4, ds - 0.4)
				var fp := lip + dirv * run
				xs.append(fp.x)
				zs.append(fp.y)
				surfs.append(nk)
				wds.append(wd)
				hws.append(hw)
				foots.append(xs.size() - 1)
				sk = nk
			xs.append(pos.x)
			zs.append(pos.y)
			surfs.append(sk)
			wds.append(wd)
			hws.append(hw)
			s_prev = sk
			if in_water:
				ended_in_water = true
				break
		var n := xs.size()
		if n < 6:
			return
		reached = reached and ended_in_water
		# wider, deeper plunge pools below each waterfall
		for j in foots:
			var dd := 0.0
			for i in range(j, n):
				if i > j:
					dd += Vector2(xs[i] - xs[i - 1], zs[i] - zs[i - 1]).length()
				if dd > 28.0:
					break
				var w := exp(-dd / 8.0)
				hws[i] = hws[i] * (1.0 + 0.8 * w)
				wds[i] = wds[i] + 1.3 * w
		var beds := PackedFloat32Array()
		var steeps := PackedFloat32Array()
		var falls: Array = []
		var cliffs: Array = []                          # [lip x, lip surface, lip z, foot x, foot surface, foot z, half width, drop, lip index]
		for j in foots:
			cliffs.append([xs[j - 1], surfs[j - 1], zs[j - 1], xs[j], surfs[j], zs[j], hws[j - 1], surfs[j - 1] - surfs[j], j - 1])
		for i in n:
			beds.append(surfs[i] - wds[i])
			var sl := 0.0
			if i < n - 1:
				var ln := maxf(Vector2(xs[i + 1] - xs[i], zs[i + 1] - zs[i]).length(), 0.1)
				var drp := surfs[i] - surfs[i + 1]
				sl = drp / ln
				if sl > 0.9 and drp >= fall_height * 0.6:
					falls.append(Vector4(xs[i + 1], surfs[i + 1], zs[i + 1], drp))
			steeps.append(smoothstep(0.22, 0.7, sl))
		var id := rivers.size()
		var minx := 1e9
		var maxx := -1e9
		var minz := 1e9
		var maxz := -1e9
		for i in n:
			minx = minf(minx, xs[i])
			maxx = maxf(maxx, xs[i])
			minz = minf(minz, zs[i])
			maxz = maxf(maxz, zs[i])
		for i in n - 1:
			var o := seg.size()
			seg.resize(o + S)
			seg[o] = xs[i]
			seg[o + 1] = zs[i]
			seg[o + 2] = xs[i + 1]
			seg[o + 3] = zs[i + 1]
			seg[o + 4] = beds[i]
			seg[o + 5] = beds[i + 1]
			seg[o + 6] = hws[i]
			seg[o + 7] = hws[i + 1]
			seg[o + 8] = surfs[i]
			seg[o + 9] = surfs[i + 1]
			seg[o + 10] = float(id)
			seg[o + 11] = steeps[i]
			var reach := maxf(hws[i], hws[i + 1]) * 1.9 + 5.0
			_hash_box(shash, o / S, minf(xs[i], xs[i + 1]) - reach, maxf(xs[i], xs[i + 1]) + reach, minf(zs[i], zs[i + 1]) - reach, maxf(zs[i], zs[i + 1]) + reach)
		rivers.append({"id": id, "kind": kind, "x": xs, "z": zs, "bed": beds, "surf": surfs, "hw": hws, "steep": steeps, "falls": falls, "cliffs": cliffs,
			"minx": minx - 20.0, "maxx": maxx + 20.0, "minz": minz - 20.0, "maxz": maxz + 20.0})
		if kind == 1:
			_add_pond(xs[0], zs[0], 2.4, surfs[0] + 0.05, 0.9, 3.0, 1)
		if not reached:
			var rr := lerpf(9.0, 17.0, r1)
			_add_pond(xs[n - 1], zs[n - 1], rr, surfs[n - 1], 3.0, 8.0, 0)


	func _hash_box(dict: Dictionary, id: int, x0: float, x1: float, z0: float, z1: float) -> void:
		for i in range(floori(x0 / HC), floori(x1 / HC) + 1):
			for j in range(floori(z0 / HC), floori(z1 / HC) + 1):
				var k := _hk(i, j)
				if dict.has(k):
					var arr: PackedInt32Array = dict[k]
					arr.append(id)
					dict[k] = arr
				else:
					dict[k] = PackedInt32Array([id])


	func _add_pond(x: float, z: float, r: float, level: float, depth: float, ring: float, kind: int) -> void:
		var id := ponds.size()
		ponds.append({"x": x, "z": z, "r": r, "level": level, "depth": depth, "ring": ring, "kind": kind})
		_hash_box(phash, id, x - r - ring, x + r + ring, z - r - ring, z + r + ring)


	# ---- using them ----
	## Takes the lock for a query. Returns false if this is the main thread and the rivers for the spot are not ready (it never waits).
	func _enter(x: float, z: float) -> bool:
		var main := OS.get_thread_caller_id() == main_tid
		if main and not main_blocking:
			if not mtx.try_lock():
				return false
			var rc := Vector2i(floori(x / cell), floori(z / cell))
			if not done_regions.has(rc):
				mtx.unlock()
				prewarm(x, z)
				return false
			return true
		mtx.lock()
		_ensure_region_locked(x, z)
		return true


	## Starts working out the rivers around a spot in the background, so nothing waits for them later.
	func prewarm(x: float, z: float) -> void:
		var rc := Vector2i(floori(x / cell), floori(z / cell))
		if not mtx.try_lock():
			return
		var need := not done_regions.has(rc) and not queued.has(rc)
		if need:
			queued[rc] = true
		mtx.unlock()
		if need:
			WorkerThreadPool.add_task(_prewarm_task.bind(x, z))


	func _prewarm_task(x: float, z: float) -> void:
		mtx.lock()
		_ensure_region_locked(x, z)
		mtx.unlock()


	## Lowers the ground h at (x, z) to make river channels and ponds.
	func carve(x: float, z: float, h: float) -> float:
		if not _enter(x, z):
			return h
		var out := h
		var key := _hk(floori(x / HC), floori(z / HC))
		var ids = shash.get(key)
		if ids != null:
			var best := 1e9
			var bo := -1
			var bt := 0.0
			var bd := 0.0
			for id in ids:
				var o: int = id * S
				var r := _seg_near(o, x, z)
				if r.x < 0.0:
					continue
				var edge := r.x - lerpf(seg[o + 6], seg[o + 7], r.y)
				if edge < best:
					best = edge
					bo = o
					bt = r.y
					bd = r.x
			if bo >= 0:
				var hw := lerpf(seg[bo + 6], seg[bo + 7], bt)
				var bed := lerpf(seg[bo + 4], seg[bo + 5], bt)
				var surf := lerpf(seg[bo + 8], seg[bo + 9], bt)
				if bd < hw:
					var q := bd / hw
					out = bed + (surf - bed) * q * q                # the channel floor is set to the river bed (raised or cut)
				else:
					var mm := smoothstep(0.0, 1.0, (bd - hw) / (hw * 0.9 + 4.0))
					out = lerpf(surf, h, mm)                        # banks blend from the water's edge into the ground
		var pids = phash.get(key)
		if pids != null:
			for id in pids:
				var pd: Dictionary = ponds[id]
				var d2 := Vector2(x - float(pd["x"]), z - float(pd["z"])).length()
				var r2: float = pd["r"]
				var ring: float = pd["ring"]
				var lv: float = pd["level"]
				if d2 >= r2 + ring:
					continue
				if d2 < r2:
					var bowl := lv - float(pd["depth"]) * (1.0 - smoothstep(r2 * 0.5, r2, d2))
					out = minf(out, bowl)
				else:
					var mk := 1.0 - smoothstep(1.0, ring, d2 - r2)
					out = lerpf(out, lv + 0.45, mk)
		mtx.unlock()
		return out


	## [lateral distance, t along the segment] for the segment starting at float offset o, or (-1, 0) if the point is too far from it.
	func _seg_near(o: int, x: float, z: float) -> Vector2:
		var ax := seg[o]
		var az := seg[o + 1]
		var abx := seg[o + 2] - ax
		var abz := seg[o + 3] - az
		var l2 := abx * abx + abz * abz
		var t := clampf(((x - ax) * abx + (z - az) * abz) / maxf(l2, 0.0001), 0.0, 1.0)
		var dx := x - (ax + abx * t)
		var dz := z - (az + abz * t)
		var d := sqrt(dx * dx + dz * dz)
		var hw := lerpf(seg[o + 6], seg[o + 7], t)
		if d > hw * 1.9 + 4.0:
			return Vector2(-1.0, 0.0)
		return Vector2(d, t)


	## The height of the river or pond water at (x, z), or NAN if the spot is not in the water of one (grow widens the edge).
	func surface_at(x: float, z: float, grow: float = 0.0) -> float:
		if not _enter(x, z):
			return NAN
		var res := NAN
		var key := _hk(floori(x / HC), floori(z / HC))
		var ids = shash.get(key)
		if ids != null:
			for id in ids:
				var o: int = id * S
				var r := _seg_near(o, x, z)
				if r.x < 0.0:
					continue
				var hw := lerpf(seg[o + 6], seg[o + 7], r.y)
				if r.x <= hw + grow:
					res = lerpf(seg[o + 8], seg[o + 9], r.y)
					break
		if is_nan(res):
			var pids = phash.get(key)
			if pids != null:
				for id in pids:
					var pd: Dictionary = ponds[id]
					if Vector2(x - float(pd["x"]), z - float(pd["z"])).length() <= float(pd["r"]) + grow:
						res = float(pd["level"]) - float(pd.get("drain", 0.0))
						break
		mtx.unlock()
		return res


	## The way the river is flowing at (x, z) as (dir x, dir z, speed in m/s), or zeros when not in a river.
	func flow_at(x: float, z: float) -> Vector3:
		if not _enter(x, z):
			return Vector3.ZERO
		var res := Vector3.ZERO
		var key := _hk(floori(x / HC), floori(z / HC))
		var ids = shash.get(key)
		if ids != null:
			for id in ids:
				var o: int = id * S
				var r := _seg_near(o, x, z)
				if r.x < 0.0:
					continue
				var hw := lerpf(seg[o + 6], seg[o + 7], r.y)
				if r.x <= hw:
					var dv := Vector2(seg[o + 2] - seg[o], seg[o + 3] - seg[o + 1]).normalized()
					res = Vector3(dv.x, dv.y, 0.7 + seg[o + 11] * 3.5)
					break
		mtx.unlock()
		return res


	## True if a river or pond comes within about `rad` metres of (x, z). Always works out the rivers first (never skips).
	func drain_pond_at(x: float, z: float, amount: float) -> bool:
		if not _enter(x, z):
			return false
		var done := false
		var pids = phash.get(_hk(floori(x / HC), floori(z / HC)))
		if pids != null:
			for id in pids:
				var pd: Dictionary = ponds[id]
				if Vector2(x - float(pd["x"]), z - float(pd["z"])).length() <= float(pd["r"]) + 1.5:
					pd["drain"] = minf(float(pd.get("drain", 0.0)) + amount, float(pd["depth"]) * 0.85)
					done = true
					break
		mtx.unlock()
		return done


	func near_river(x: float, z: float, rad: float) -> bool:
		mtx.lock()
		_ensure_region_locked(x, z)
		var hit := false
		var pts: Array = [Vector2.ZERO]
		for i in 8:
			var a := TAU * float(i) / 8.0
			pts.append(Vector2.from_angle(a) * rad * 0.5)
			pts.append(Vector2.from_angle(a) * rad)
		for p in pts:
			var pv: Vector2 = p
			var px: float = x + pv.x
			var pz: float = z + pv.y
			var key := _hk(floori(px / HC), floori(pz / HC))
			var ids = shash.get(key)
			if ids != null:
				for id in ids:
					if _seg_near(int(id) * S, px, pz).x >= 0.0:
						hit = true
						break
			var pids = phash.get(key)
			if not hit and pids != null:
				for id in pids:
					var pd: Dictionary = ponds[id]
					if Vector2(px - float(pd["x"]), pz - float(pd["z"])).length() < float(pd["r"]) + float(pd["ring"]) + 4.0:
						hit = true
						break
			if hit:
				break
		mtx.unlock()
		return hit


	## Rivers and ponds whose area comes within radius of (x, z): [rivers, ponds] (the dictionaries are never changed once made).
	func near(x: float, z: float, radius: float) -> Array:
		if not _enter(x, z):
			return [[], []]
		var rs: Array = []
		for rv in rivers:
			if x > float(rv["minx"]) - radius and x < float(rv["maxx"]) + radius and z > float(rv["minz"]) - radius and z < float(rv["maxz"]) + radius:
				rs.append(rv)
		var ps: Array = []
		for pd in ponds:
			if absf(x - float(pd["x"])) < radius + 40.0 and absf(z - float(pd["z"])) < radius + 40.0:
				ps.append(pd)
		mtx.unlock()
		return [rs, ps]
