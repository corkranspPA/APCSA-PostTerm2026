class_name ChopMarks
extends RefCounted
## Axe cuts in a tree trunk: a pale wedge with a dark slit, stuck on the side of the trunk that faces the player.

static var _mat_pale: StandardMaterial3D
static var _mat_dark: StandardMaterial3D


static func _mats() -> void:
	if _mat_pale == null:
		_mat_pale = StandardMaterial3D.new()
		_mat_pale.albedo_color = Color(0.86, 0.68, 0.45)
		_mat_pale.roughness = 1.0
		_mat_dark = StandardMaterial3D.new()
		_mat_dark.albedo_color = Color(0.1, 0.06, 0.04)
		_mat_dark.roughness = 1.0


## Adds one chop mark on the trunk at `tree_pos` (radius `radius`) at height `y`, on the side facing `from`. Returns the mark node.
static func add(parent: Node, tree_pos: Vector3, radius: float, y: float, from: Vector3, seed_i: int) -> Node3D:
	_mats()
	var out := Vector3(from.x - tree_pos.x, 0.0, from.z - tree_pos.z)
	if out.length() < 0.01:
		out = Vector3.FORWARD
	out = out.normalized()
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_i * 7 + 3
	var root := Node3D.new()
	root.top_level = true
	parent.add_child(root)
	var side := out.rotated(Vector3.UP, rng.randf_range(-0.35, 0.35))
	root.global_position = Vector3(tree_pos.x, y, tree_pos.z) + side * (radius * 0.97)
	var basis := Basis.looking_at(-side, Vector3.UP)                 # its flat face looks out from the trunk
	basis = basis * Basis(Vector3.BACK, rng.randf_range(-0.5, 0.5))   # a slanted cut
	root.global_transform.basis = basis
	var w := radius * 1.1
	var pale := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(w, 0.16, 0.06)
	pale.mesh = bm
	pale.material_override = _mat_pale
	root.add_child(pale)
	var dark := MeshInstance3D.new()
	var dm := BoxMesh.new()
	dm.size = Vector3(w * 0.85, 0.045, 0.08)
	dark.mesh = dm
	dark.material_override = _mat_dark
	dark.position = Vector3(0, 0.0, 0.01)
	root.add_child(dark)
	return root
