extends Node
## MUSIC: plays the game tune on a loop, fading in at the start. Needs game_theme.ogg in your project (res://game_theme.ogg).
## Turn it off with `enabled`, or change the volume. Press M to mute or unmute.

@export var enabled := true
@export_file("*.ogg", "*.wav", "*.mp3") var music_path := "res://game_theme.ogg"
@export_range(-40.0, 6.0) var volume_db := -10.0
@export var fade_in_seconds := 4.0
@export var mute_key := KEY_M

var _player: AudioStreamPlayer
var _muted := false
var _fade := 0.0


func _ready() -> void:
	if not enabled:
		return
	var st := load(music_path) as AudioStream
	if st == null:
		push_warning("music_player: could not load %s. Put game_theme.ogg in your project." % music_path)
		return
	if st is AudioStreamOggVorbis:
		(st as AudioStreamOggVorbis).loop = true
	elif st is AudioStreamWAV:
		(st as AudioStreamWAV).loop_mode = AudioStreamWAV.LOOP_FORWARD
	elif st is AudioStreamMP3:
		(st as AudioStreamMP3).loop = true
	_player = AudioStreamPlayer.new()
	_player.stream = st
	_player.volume_db = -60.0
	_player.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(_player)
	_player.play()


func _process(delta: float) -> void:
	if _player == null:
		return
	_fade = minf(_fade + delta / maxf(fade_in_seconds, 0.1), 1.0)
	var target := -80.0 if _muted else lerpf(-45.0, volume_db, _fade)
	_player.volume_db = lerpf(_player.volume_db, target, clampf(delta * 4.0, 0.0, 1.0))


func _unhandled_key_input(event: InputEvent) -> void:
	var k := event as InputEventKey
	if k != null and k.pressed and not k.echo and k.keycode == mute_key:
		_muted = not _muted
