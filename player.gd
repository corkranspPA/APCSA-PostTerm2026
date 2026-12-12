extends CharacterBody3D

@export var speed := 7.0            # brisk walking pace, m/s
@export var sprint_speed := 11.5    # top sustained sprint, m/s
@export var crouch_speed := 2.6     # crouched movement speed, m/s

@export var jump_velocity := 4.5
@export var mouse_sensitivity := 0.002
@export var crouch_lerp_speed := 10.0

# -------------------------
# PLAYER SHADOW — an invisible capsule that only casts a shadow (first-person has no body mesh)
# -------------------------
@export var player_shadow_enabled := true
var shadow_mesh: MeshInstance3D

# -------------------------
# GROUND / AIR MOVEMENT (snappy, ULTRAKILL-ish)
# -------------------------
@export var ground_accel := 60.0          # how quickly velocity ramps toward target speed
@export var ground_decel := 55.0          # how quickly velocity bleeds off when stopping/turning
@export var ground_overspeed_decel := 10.0 # how slowly extra momentum (from a jump, dash or slide) fades on the ground
@export var air_accel := 16.0             # air strafing / air control
@export var fall_gravity_mult := 1.35     # heavier fall than rise = snappier jumps

@export var sprint_ramp_time := 0.25      # seconds to build up from standstill to full sprint speed
@export var backpedal_speed_mult := 0.75  # running backwards is slower than forward
@export var strafe_speed_mult := 0.9      # side-stepping is slower than a straight sprint

@export var uphill_slowdown_strength := 0.5    # 0 = no effect, 1 = strong slowdown running uphill
@export var downhill_speedup_strength := 0.3   # 0 = no effect, 1 = strong speedup running downhill
@export var turn_brake_mult := 1.8             # extra deceleration when reversing direction sharply
@export var turn_brake_dot_threshold := -0.3   # how sharp a direction change counts as "reversing"

var sprint_ramp := 0.0  # 0..1, how "spooled up" the current sprint is

# -------------------------
# STAMINA (fatigue while sprinting)
# -------------------------
@export var max_stamina := 15.0          # raised from 10 (with dash_stamina_cost 3 that's 5 dashes)
@export var stamina_drain_rate := 1.0        # stamina lost per second while actively sprinting
@export var stamina_regen_rate := 4.0        # stamina gained per second once recovering
@export var stamina_regen_delay := 0.5       # seconds after you stop sprinting before regen kicks in
@export var min_stamina_to_sprint := 0.5     # can't START a new sprint below this
@export var low_stamina_speed_mult := 0.55   # sprint speed multiplier once fully gassed
@export var stamina_taper_ratio := 0.3       # below this fraction of max stamina, speed starts tapering

var stamina := 15.0
var stamina_regen_timer := 0.0

# Each jump takes one chunk of stamina (nothing more is drained while you're in the air); hitting a wall gives it back.
@export var jump_stamina_cost := 1.5          # one-time stamina taken per ground jump / bunny hop (never blocks the jump; bottoms out at 0)
@export var wall_hit_stamina_burst := 2.0     # instant stamina gained the moment you hit a wall in the air
@export var wall_stamina_regen_rate := 6.0    # stamina gained per second while touching / clinging to a wall
@export var wall_hit_cooldown := 0.4          # seconds before another wall hit can give the burst again (stops wall-spam abuse)

var was_wall_contact := false
var wall_hit_cooldown_timer := 0.0

# -------------------------
# HEALTH (red) / SHIELD (blue)
# -------------------------
@export var max_health := 100.0
@export var health_regen_rate := 2.0         # per second once regen delay passes (0 = off, rely on shield + pickups)
@export var health_regen_delay := 4.0        # seconds after last hit before health can start regenerating
@export var invuln_time := 0.4               # brief invulnerability window right after a hit

@export var max_shield := 50.0
@export var shield_regen_rate := 8.0         # per second once regen delay passes
@export var shield_regen_delay := 3.0        # seconds after last hit before shield starts regenerating
@export var shield_break_extra_delay := 2.0  # EXTRA wait before regen if a hit fully breaks the shield

var health := 100.0
var health_regen_timer := 0.0
var invuln_timer := 0.0

var shield := 50.0
var shield_regen_timer := 0.0

var is_dead := false

# -------------------------
# DEATH / RESPAWN
# -------------------------
@export var respawn_delay := 1.5          # seconds on the death screen after dying to damage
@export var void_respawn_delay := 0.5     # shorter wait when you fall off the map
@export var kill_height := -20.0          # fall below this Y and you die
@export var respawn_invuln_time := 1.5    # brief spawn protection after coming back

var spawn_position := Vector3.ZERO
var spawn_yaw := 0.0

# Emitted whenever health/shield/stamina change, so the HUD can just connect
# once and read player.health / player.shield / player.stamina.
signal stats_changed
signal died
signal shield_broken   # shield just hit zero from a hit (good hook for a sound / screen flash)
signal respawned       # fired after the player comes back to life
signal knocked_down    # an air roll was botched and you hit the floor (hook a thud sound here)
signal roll_wall_bounced # a roll hit a wall and kicked you off it
signal burrow_started  # NEW: you started sinking into the ground (hook a sound here)
signal burrow_finished # NEW: you popped out of the ground

# -------------------------
# JUMP BOOST SYSTEM
# -------------------------
@export var sprint_jump_boost := 1.35

@export var wall_jump_up_boost := 1.6
@export var wall_jump_speed_scale := 1.35
@export var min_wall_jump_up := 5.5
@export var max_wall_jump_up := 8.0

@export var slide_jump_boost := 1.4
@export var slide_exit_speed_boost := 1.25

# -------------------------
# DASH SYSTEM (multiple charges, i-frames, keeps momentum)
# -------------------------
@export var dash_speed := 20.0
@export var dash_duration := 0.15
@export var dash_cooldown := 0.2            # short delay between back-to-back dashes
@export var dash_stamina_cost := 3.0        # stamina spent per dash/roll (10 max = 3 dashes)
@export var dash_exit_momentum := 0.55      # fraction of dash speed kept when the dash ends
@export var dash_grants_iframes := true     # can't be hurt mid-dash

# Dashing while crouched or sliding = a ground roll. Dashing in mid-air = an air roll (gentler, see below).
@export var roll_speed := 10.5              # starting speed of the roll (eases out over its duration)
@export var roll_duration := 0.75     # longer roll = slower, easier-to-watch spin
@export var roll_exit_momentum := 0.7       # fraction of roll speed kept when it ends
@export var roll_grants_iframes := true
@export var roll_iframe_time := 0.3         # seconds of invulnerability at the start of a roll
@export var roll_full_spin := true            # true = visible full camera flip (it now pivots at the side of your body and stays above the ground)
@export var roll_spin_degrees := 360.0        # how far the camera rotates during a ground roll (only if roll_full_spin is on)
@export var roll_camera_tilt_degrees := 12.0  # tilt amount used when roll_full_spin is off
# Comfort aids while rolling: a vignette hides the fast-moving screen edges and a narrower FOV
# reduces peripheral motion — both are well-known ways to cut motion sickness.
@export var roll_vignette_boost := 0.5        # extra squint-vignette during a ground roll (needs the eyelid overlay)
@export var roll_fov_change := -4.0           # FOV added during a ground roll (negative = narrower)
@export var roll_fov_kick := 6.0              # extra FOV that follows the speed surge, so the launch feels fast
@export var ground_roll_surge := 0.25         # extra speed at the start of a ground roll, as a fraction of its speed
# The camera can flip around the edge of your body on the side you roll toward. 0 = it stays put and just tilts
# (no more swinging down through the ground).
@export var roll_pivot_edge_scale := 1.0      # how far out the pivot sits: 1 = the body's edge, 0 = spin on the spot
@export var roll_pivot_height_offset := 0.0   # pivot height relative to the camera (metres; negative = lower, like the shoulder/hip)
@export var roll_camera_min_height := 0.45    # the camera never drops below this height above your feet during a roll (raise it if it still clips)

var _roll_cam_offset := Vector3.ZERO           # camera shift currently applied for the pivot (removed before the camera is repositioned)

# -------------------------
# AIR ROLL — easier on the eyes than the ground roll
# -------------------------
# Air rolls NEVER move or rotate the camera. Instead the momentum comes from SPEED: you surge forward a
# little in the roll direction, then ease back down to the speed you came in with.
@export var air_roll_speed_boost := 0.3        # peak extra speed as a fraction of your entry speed (0.3 = +30%)
@export var air_roll_min_speed := 7.0          # entry speed used if you were slower than this (e.g. a standing jump)
@export var air_roll_gravity_mult := 0.12      # gravity during an air roll (0 = none). Low = a flat, level air dash instead of a diagonal drop
@export var air_roll_hold_height := true       # true = the fall (or rise) is cancelled the moment an air roll starts, so you dash level
@export var air_roll_fov_kick := 5.0           # FOV widens by this much at the peak of the surge, then settles
@export var air_roll_vignette_boost := 0.15    # light vignette so the screen edges don't swim
# If you land before the air roll is this far along (0..1), you botch it and tumble. Set to 0 to disable.
# (A hop too short to finish the roll never botches: the roll just ends when you land.)
@export var air_roll_complete_progress := 0.7

# -------------------------
# ROLL WITH THE MOVEMENT KEYS
# -------------------------
# Double-tap a movement key (W/A/S/D or stick) to roll that way — no mouse, no crouch, no extra button.
# Works on the ground and in the air. The normal dash button still works too.
@export var roll_double_tap_enabled := true
@export var roll_double_tap_window := 0.25    # seconds between the two taps
@export var roll_input_buffer := 0.2          # a tap made slightly early (cooldown / mid-roll) still fires when it's allowed

var last_tap_time := {}                        # action name -> time of its last fresh press
var roll_request_pending := false
var roll_request_dir := Vector2.ZERO           # local input direction (x = right, y = back) of the tapped key
var roll_buffer_timer := 0.0

# -------------------------
# FAILED ROLL / KNOCKDOWN
# -------------------------
@export var knockdown_duration := 0.6          # total seconds on the ground before you can act again (keep under 1s)
@export var knockdown_friction := 14.0         # how quickly you skid to a stop while down
@export var knockdown_camera_tilt_degrees := 14.0
@export var knockdown_camera_drop := 0.3       # extra camera height lost while down (rises back up as you get up)

# -------------------------
# ROLL INTO WALL = WALL BOUNCE
# -------------------------
@export var roll_wall_bounce := false             # off: dashing into a wall no longer bounces you off it
@export var roll_wall_bounce_speed_mult := 1.0       # how much of the roll's speed carries into the bounce
@export var roll_wall_bounce_up_mult := 0.75         # scales the normal wall-jump height (1.0 = same as a wall jump)
@export var roll_wall_bounce_stamina_refund := 1.5   # stamina given back so you can chain into another dash
@export var roll_wall_bounce_min_dot := 0.35         # how head-on the roll must be (0 = any touch, 1 = perfectly head-on)

var is_dashing := false
var is_rolling := false                     # true while a crouched dash (roll) is happening
var roll_is_air := false                    # this roll was started in mid-air
var roll_can_botch := true                  # false when the hop was too short to finish an air roll (so landing early is fine)
var roll_progress := 0.0                    # 0..1 through the current roll (drives the camera spin)
var roll_current_speed := 0.0               # speed of the current roll (never slower than the speed you started it at)
var dash_timer := 0.0
var dash_cooldown_timer := 0.0
var dash_direction := Vector3.ZERO

# Knockdown state. Weapon scripts can check player.is_knocked_down to block shooting while down.
var is_knocked_down := false
var knockdown_timer := 0.0
var knockdown_tilt_sign := 1.0
var restore_camera_pitch := false

# -------------------------
# BURROW (E) — NEW: sink into the ground, come out behind the nearest enemy (or ahead if none)
# -------------------------
@export var burrow_enabled := true
@export var shadow_warp_unlocked := false      # the shadow warp stays in the game but you can't use it yet (turn this on to unlock it)
@export var burrow_distance := 22.0         # CHANGED (was 8): how far ahead you come out when no enemy is near
@export var burrow_aim_degrees := 22.0         # NEW: an enemy only counts if it is within this angle of where you are looking (and you can see it)
@export var burrow_enemy_range := 60.0      # CHANGED (was 30): nearest enemy within this range is the target
@export var burrow_behind_distance := 2.0   # how far behind the enemy you come out
@export var burrow_sink_time := 0.42        # CHANGED: going in takes the same time as coming out (it is the exit played backwards)
@export var burrow_rise_time := 0.42        # CHANGED: the backflip out of the ground takes this long (before burrow_time_scale)
@export var burrow_depth := 2.2             # how far down you sink (deeper than the camera height so the screen goes under)
@export var burrow_cooldown := 3.0
@export var burrow_pop_velocity := 0.0      # CHANGED (was 5): the flip arc already does the hop
@export var burrow_time_scale := 1.8        # NEW: slows the WHOLE burrow animation (1.0 = old speed, 2.0 = twice as slow)
@export var burrow_preroll_degrees := 60.0  # NEW: the flip starts winding up underground, so you break the surface already mid-flip (and the spin never starts with a jolt)
@export var burrow_dive_degrees := 55.0     # NEW: how far you tip forward, face first, as you go in
@export var burrow_launch_frac := 0.2       # NEW: how early in the exit you leave the ground (0.2 = 20% in). Smaller = harder launch and a higher flip
@export var burrow_travel_time := 0.12      # NEW: how long the shadow streak takes to race to the exit spot
@export var burrow_stealth_time := 1.5      # NEW: enemies can't see or hear you for this long after you come out
@export var burrow_camera_hold := 0.35      # NEW: how high above the found ground the camera stops while you dive (raise it if your head still clips into the ground)
@export var burrow_shadow_lift := 0.03       # CHANGED (was 0.3): the shadow floats just this far above the ground height that is found under you
@export var burrow_wall_fly_distance := 7.0   # NEW: how far you fly out from the wall's far face before landing
@export var burrow_wall_exit_speed := 5.0     # NEW: forward speed you keep when you land, so you carry on moving away from the wall
@export var burrow_wall_arc := 1.4            # NEW: how high the flight arcs out of the wall
@export var burrow_wall_max_thickness := 40.0 # NEW: the thickest wall / hill you can go through
@export var burrow_look_range := 45.0         # NEW: how far away the spot you look at can be (the portal opens where your view hits the ground / a wall)
@export var burrow_wall_reach := 1.3         # NEW: how close you must be to a wall (and facing it) for E to go through it
@export var burrow_shadow_enabled := true   # NEW: dark pools, wisps and a shadow streak
@export var burrow_into_walls := true       # NEW: E while clinging to (or touching) a wall in the air phases you into the wall, instead of the ground

var is_burrowing := false
var burrow_phase := 0                       # 1 = sinking, 2 = shadow travel, 3 = rising
var burrow_timer := 0.0
var burrow_cooldown_timer := 0.0
var burrow_start := Vector3.ZERO
var burrow_exit := Vector3.ZERO
var burrow_look = null                      # world position to face when you come out (null = keep facing)
var burrow_yaw := 0.0
var burrow_cam_lift := 0.0                  # NEW: keeps the camera from sinking below the ground surface while you burrow
var burrow_wall_exit := false               # NEW: this burrow flies out of a wall instead of rising out of the ground
var burrow_wall_face := Vector3.ZERO        # NEW: where the far face of the wall is (the point you fly out from)
var burrow_wall_dir := Vector3.ZERO         # NEW: the direction you fly out (straight through the wall)
var burrow_wall_portal := Vector3.ZERO      # NEW: the exact spot on the wall you looked at (centre of the wall portal)
var burrow_wall_y0 := 0.0                  # NEW: height you burst out of the wall at
var burrow_wall_fly := 0.0                  # NEW: horizontal distance from the wall face to where you land
var burrow_travel_to := Vector3.ZERO        # NEW: where the underground travel ends (under the far face for a wall)
var burrow_front_flip := false              # NEW: true when you are coming out of a wall (front flip instead of backflip)
var burrow_crossed := false                 # NEW: true once you have gone through the ground surface on the way in
var burrow_enter_wall := false              # NEW: this burrow started by phasing into a wall (not by sinking into the ground)
var burrow_enter_dir := Vector3.ZERO        # NEW: the direction you phase into the wall (straight into it)
var shadow_cover_target := 0.0              # NEW: where the black screen wants to be; the real value eases toward it
var shadow_cover_cur := 0.0
var _void_env: Environment = null            # NEW: solid-black camera environment used while the screen is (nearly) black
var _saved_cam_env: Environment = null
var shadow_cover_rect: ColorRect = null     # NEW: full-screen black "shadow passing over your eyes" overlay
var stealth_timer := 0.0                    # NEW: while > 0, enemies can't notice you (enemy.gd reads this)
var _shadow_shader: Shader = null
var _shadow_shader_top: Shader = null       # NEW: same shader but drawn over the terrain (never hidden by a bump)
var _saved_cam_near := -1.0                # NEW: the camera's real near plane, put back after the burrow
var _terrain_node: Node = null              # NEW: your terrain script (found by its height_at method), used for the exact ground height
var burrow_surface_y := 0.0                 # NEW: the real ground height found under you; the shadow sits on it and the camera stops on it
var _shadow_streak: MeshInstance3D = null
var _shadow_streak_mat: ShaderMaterial = null
var _shadow_trail: CPUParticles3D = null

# -------------------------
# GROUND SLAM (press crouch in the air)
# -------------------------
@export var slam_speed := 42.0
@export var slam_air_drag := 25.0            # how fast sideways speed dies while slamming
@export var slam_damage := 60.0
@export var slam_radius := 6.0
@export var slam_bounce_velocity := 11.0     # hold jump on landing for a big bounce

var is_slamming := false
var in_water := false                      # set by water.gd while you are floating/swimming (crouch then dives instead of slamming)

# -------------------------
# SLIDE SYSTEM
# -------------------------
@export var slide_base_speed := 14.0
@export var slide_duration := 1.0
@export var slide_friction := 4.5
@export var slide_burst := 1.6
@export var slope_slide_boost := 2.2
@export var slide_gravity_mult := 0.0         # NEW: extra gravity pull down a slope (0 = none: speed is only kept, not added. Raise it to speed up downhill)
@export var slide_slope_friction_mult := 0.15 # NEW: friction left on a slope (0 = none). This is what lets a slide keep going down a hill
@export var slide_downhill_steer := 14.0       # NEW: how quickly a slide on a slope swings round to head straight DOWN the hill (not sideways across it)
@export var slide_max_speed := 40.0           # NEW: top speed a slide can reach going downhill
@export var slide_snap_length := 1.5          # NEW: how firmly you stick to the ground while sliding fast downhill (stops you launching off every bump)
@export var slide_floor_angle := 70.0         # NEW: steepest ground (degrees) a slide still counts as ground and not a wall
@export var slide_keep_going_slope := 0.12    # NEW: slope (sine of the angle, 0.12 = about 7 degrees) above which a slide never runs out: it just keeps going downhill
@export var slide_from_walk := true          # crouch while moving fast enough slides even if not sprinting

var is_sliding := false
var slide_timer := 0.0
var slide_direction := Vector3.ZERO
var slide_speed := 0.0
var slide_air_time := 0.0
var _base_floor_snap := 0.1
var _base_floor_angle := 0.785398

# -------------------------
# KNOCKBACK (from enemy hits)
# -------------------------
var knockback_timer := 0.0

# -------------------------
# FOV SYSTEM
# -------------------------
@export var normal_fov := 75.0
@export var sprint_fov := 90.0      # CHANGED (was 105): widens while sprinting. Cyberpunk keeps it fairly subtle
@export var slide_fov := 110.0      # widens further while sliding
@export var dash_fov := 100.0       # dash also widens briefly for a burst-of-speed feel
@export var slam_fov := 112.0       # slam stretches the view while diving
@export var fov_speed := 9.0

var current_fov := 75.0

# -------------------------
# CAMERA
# -------------------------
@export var slide_tilt_amount := 8.0
@export var slide_lean_amount := 0.12

@onready var head: Node3D = $Head
@onready var camera: Camera3D = $Head/Camera3D
@onready var collision: CollisionShape3D = $CollisionShape3D
@onready var Weapon = $Head/Camera3D/weapon  # matches the lowercase "weapon" node in the scene tree

var pitch := 0.0
var mouse_captured := true

var is_crouching := false
var is_sprinting := false

var stand_height := 2.0
var crouch_height := 1.2

var stand_cam_y := 1.6
var crouch_cam_y := 0.8

var headspace_check_distance := 0.6

# -------------------------
# HEAD BOB
# -------------------------
var bob_time := 0.0
var base_camera_pos := Vector3.ZERO
var base_camera_rot_x := 0.0

@export var walk_bob_speed := 8.0          # (not used any more: the bob follows your footsteps, see walk_stride_length)
@export var sprint_bob_speed := 13.0       # (not used any more)
@export var crouch_bob_speed := 5.0        # (not used any more)

# Walking: much calmer than before. Just a faint footstep rhythm.
@export var walk_bob_amount := 0.022       # CHANGED (was 0.09): how far the camera dips on each step while walking (metres)
@export var walk_bob_sway := 0.006         # NEW: side-to-side drift while walking (metres)
@export var walk_stride_length := 2.8      # NEW: metres covered per footstep while walking (bigger = slower rhythm)
@export var crouch_bob_amount := 0.012

# Sprinting, Cyberpunk style: the camera drops and leans into the run, and every footfall hits: it dips, nods forward and
# rolls a little toward the foot that landed, in time with your actual speed.
@export var sprint_bob_amount := 0.075     # CHANGED: dip at each footfall (metres)
@export var sprint_bob_sway := 0.045       # NEW: side-to-side sway as you run
@export var sprint_bob_roll_degrees := 1.3 # NEW: roll toward each landing foot
@export var sprint_bob_pitch_degrees := 1.5 # NEW: the view nods down on each footfall
@export var sprint_stride_length := 3.4    # NEW: metres covered per footstep while sprinting
@export var sprint_cam_drop := 0.12        # NEW: the camera sits lower while sprinting (metres)
@export var sprint_cam_lean_degrees := 3.0 # NEW: the view tips forward while sprinting
@export var sprint_fov_punch := 5.0        # NEW: the FOV overshoots a little as the sprint kicks in, then settles
var _step_phase := 0.0                     # advances by PI per footstep
var _bob_sprint_k := 0.0                   # 0..1 smoothed "is really sprinting"
var _swim_phase := 0.0
var _bob_roll := 0.0                       # radians, read by update_camera_tilt

# -------------------------
# BUNNY HOPPING
# -------------------------
@export var bhop_speed_boost := 1.05
@export var max_bhop_speed := 18.0
@export var auto_bhop := true

var was_on_floor := false

# -------------------------
# WALL CLING
# -------------------------
@export var wall_cling_enabled := false        # false = no wall climbing or clinging at all (steep ground is just too steep to walk up)
@export var wall_cling_min_angle := 70.0     # surfaces this steep (degrees from flat) up to wall_cling_max_angle count as a wall you can cling to and climb; gentler ground is walked on
@export var wall_cling_max_angle := 90.0     # 90 = a straight vertical wall
@export var wall_cling_gravity_scale := 0.08
@export var wall_cling_max_slide_speed := 2.0
@export var wall_cling_fov := 88.0

@export var wall_cling_move_speed := 4.0      # how fast you shuffle sideways along the wall while clinging
@export var wall_cling_climb_speed := 3.0     # how fast you climb up (forward key) or down (back key) the wall
@export var wall_cling_stick := 3.0           # a gentle push into the wall, so you stay on curved or uneven cliffs
@export var wall_cling_lose_time := 0.15      # seconds without touching the wall before you let go (the wall's edge, the top of a cliff)
var _cling_lost := 0.0
var is_wall_clinging := false
var wall_cling_normal := Vector3.ZERO

# -------------------------
# SQUINT / EYELID VIGNETTE
# -------------------------
@export var base_squint_amount := 0.1   # resting vignette pull, always applied even when idle
@export var squint_speed_ref := 11.5    # speed (m/s) that counts as "fully squinted" — match sprint_speed
@export var squint_smoothing := 6.0     # higher = vignette reacts to speed changes faster
@export var squint_extra_when_exhausted := 0.2  # extra squint added as stamina bottoms out
@export var squint_slide_boost := 0.35  # extra squint added while sliding, on top of speed
@export var squint_crouch_boost := 0.12  # slight extra squint while crouched (not sliding)
@export var squint_zoom_boost := 0.3    # extra squint while aiming/zoomed in (ADS)
@export var squint_low_health_boost := 0.3  # extra squint as health bottoms out (panic/pain vignette)

# Set true/false by the weapon script whenever ADS starts/stops (see weapon's _process,
# which already checks Input.is_action_pressed("aim")).
var is_zooming := false

# Point this at your ColorRect overlay in the editor (or set it in _ready()).
# Give the ColorRect a Unique Name (%EyelidOverlay) in your scene, or fix this path.
@onready var eyelid_overlay: ColorRect = get_node_or_null("%EyelidOverlay")

var current_squint := 0.0

# -------------------------
# DAMAGE FLASH (maroon vignette)
# -------------------------
@export var health_flash_color := Color(0.85, 0.05, 0.05)  # red: health took damage
@export var shield_flash_color := Color(0.1, 0.4, 1.0)     # blue: shield took damage
@export var both_flash_color := Color(0.6, 0.1, 0.9)       # purple: ONE hit hurt shield AND health
@export var damage_flash_min := 0.55          # flash strength for a tiny hit (0..1)
@export var damage_flash_max := 1.0           # flash strength for a big hit
@export var damage_flash_fade := 2.5          # higher = flash fades faster (about 0.4s at 2.5)
@export var damage_flash_inner := 0.3         # how far the clear centre reaches (0 = all colour, 1 = edges only)

var health_flash := 0.0
var shield_flash := 0.0
var both_flash := 0.0
var damage_flash_rect: ColorRect

# -------------------------
# WEAPON CLIP GUARD — the gun never pokes through the ground or walls
# -------------------------
# Every frame a couple of rays are cast from the camera / gun to the muzzle. If the barrel would end up inside
# level geometry, the gun is pulled back toward you and tilted up just enough to stay outside it, then eases
# back out when the way is clear. This is purely visual and is removed before weapon.gd runs each frame,
# so it never fights the weapon's own ADS / hip-position code.
@export var weapon_clip_enabled := true
@export var weapon_clip_margin := 0.12            # extra clearance beyond the muzzle (metres)
@export var weapon_clip_max_pullback := 0.7       # most the gun will be pulled back (metres)
@export var weapon_clip_lift := 0.35              # rise per metre of pull-back (keeps it from sinking while pulled in)
@export var weapon_clip_pitch_up_degrees := 28.0  # tilt up at full pull-back, so the barrel points away from the surface
@export var weapon_clip_out_speed := 28.0         # how fast it snaps back when something is in the way
@export var weapon_clip_return_speed := 9.0       # how fast it eases forward again when clear
@export_flags_3d_physics var weapon_clip_mask := 1  # which physics layers count as "solid" (1 = your level/world)

# Draw the gun on top of the level so it can never visibly poke through anything (no depth test). Applied in code
# to every material on the gun when the game starts, so you don't need the Inspector setting.
@export var weapon_draw_on_top := true
@export var weapon_render_priority := 1           # higher draws later (on top); only matters if several things are drawn on top

var _weapon_clip_amount := 0.0
var _weapon_clip_pos := Vector3.ZERO   # offset currently applied to the weapon (removed at the start of each frame)
var _weapon_clip_rot := 0.0

var head_base_pos := Vector3.ZERO   # NEW: where the Head node sits in the scene (see _update_head_pivot)


func _ready() -> void:
	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
	mouse_captured = true

	current_fov = normal_fov
	camera.fov = normal_fov

	var shape = collision.shape as CapsuleShape3D
	if shape:
		stand_height = shape.height

	stand_cam_y = camera.position.y
	crouch_cam_y = stand_cam_y - 0.8

	base_camera_pos = camera.position
	base_camera_rot_x = camera.rotation.x
	head_base_pos = head.position
	_base_floor_snap = floor_snap_length
	floor_max_angle = deg_to_rad(wall_cling_min_angle) if wall_cling_enabled else deg_to_rad(45.0)        # ground up to this steep can be walked on; steeper than that is a wall
	_base_floor_angle = floor_max_angle

	stamina = max_stamina
	health = max_health
	shield = max_shield

	# Wherever the player is placed in the scene is where they respawn.
	spawn_position = global_position
	spawn_yaw = rotation.y

	# ---- give the weapon a reference to this player ----
	if Weapon:
		Weapon.player = self
		# Make the weapon update BEFORE the player each frame, so the clip guard can run after the weapon has
		# placed itself. The guard's offset is stripped again at the start of the next frame (process_frame).
		Weapon.process_priority = -100
		get_tree().process_frame.connect(_remove_weapon_clip)
		if weapon_draw_on_top:
			_make_weapon_draw_on_top()

	# NEW: E = burrow. Added in code so you don't have to set it up in Project Settings (change KEY_E here if E is taken).
	if not InputMap.has_action("burrow"):
		InputMap.add_action("burrow")
		var ev := InputEventKey.new()
		ev.physical_keycode = KEY_E
		InputMap.action_add_event("burrow", ev)

	_build_damage_flash()
	_build_shadow_cover()
	_build_player_shadow()


func _input(event: InputEvent) -> void:
	# Double-tap a movement key = roll in that direction.
	if roll_double_tap_enabled and not is_dead and not event.is_echo():
		var tap_dirs := {
			"move_left": Vector2(-1, 0),
			"move_right": Vector2(1, 0),
			"move_forward": Vector2(0, -1),
			"move_back": Vector2(0, 1),
		}
		for action in tap_dirs:
			if event.is_action_pressed(action):
				var now := Time.get_ticks_msec() / 1000.0
				if last_tap_time.has(action) and now - last_tap_time[action] <= roll_double_tap_window:
					roll_request_pending = true
					roll_request_dir = tap_dirs[action]
					roll_buffer_timer = roll_input_buffer
					last_tap_time.erase(action)   # a third tap starts a fresh count
				else:
					last_tap_time[action] = now
				break

	if event.is_action_pressed("ui_cancel"):
		mouse_captured = !mouse_captured
		Input.set_mouse_mode(
			Input.MOUSE_MODE_CAPTURED if mouse_captured else Input.MOUSE_MODE_VISIBLE
		)


## NEW: looking up/down used to swing the camera around the Head node, which sits at your feet. This shifts the
## Head so the camera turns on the spot at eye level instead (the camera itself never moves).
func _update_head_pivot() -> void:
	var c := camera.position
	head.position = head_base_pos + c - head.transform.basis * c + Vector3(0.0, burrow_cam_lift, 0.0)


func _process(delta: float) -> void:
	_update_head_pivot()
	_update_shadow_cover(delta)
	_update_player_shadow()
	_update_weapon_clip(delta)

	# Damage flash: red for health hits, blue for shield hits. Both fade out smoothly.
	if health_flash > 0.0 or shield_flash > 0.0 or both_flash > 0.0:
		health_flash = move_toward(health_flash, 0.0, damage_flash_fade * delta)
		shield_flash = move_toward(shield_flash, 0.0, damage_flash_fade * delta)
		both_flash = move_toward(both_flash, 0.0, damage_flash_fade * delta)
		if damage_flash_rect:
			var fm := damage_flash_rect.material as ShaderMaterial
			fm.set_shader_parameter("health_intensity", health_flash)
			fm.set_shader_parameter("shield_intensity", shield_flash)
			fm.set_shader_parameter("both_intensity", both_flash)

	if eyelid_overlay and eyelid_overlay.material:
		var fatigue := 1.0 - clampf(stamina / max_stamina, 0.0, 1.0)
		var hurt := 1.0 - clampf(health / max_health, 0.0, 1.0)

		# How fast you're actually moving right now, 0..1 relative to squint_speed_ref.
		var horizontal_speed := Vector2(velocity.x, velocity.z).length()
		var speed_ratio := clampf(horizontal_speed / squint_speed_ref, 0.0, 1.0)

		# Always-on resting pull, plus more the faster you're actually going, plus fatigue and pain.
		var target_squint := base_squint_amount \
			+ speed_ratio * (1.0 - base_squint_amount) \
			+ fatigue * squint_extra_when_exhausted \
			+ hurt * squint_low_health_boost
		if is_sliding:
			target_squint += squint_slide_boost
		elif is_crouching:
			target_squint += squint_crouch_boost
		if is_zooming:
			target_squint += squint_zoom_boost
		if is_rolling:
			# air rolls use a much lighter vignette than ground rolls
			target_squint += air_roll_vignette_boost if roll_is_air else roll_vignette_boost
		target_squint = clampf(target_squint, 0.0, 1.0)

		current_squint = lerp(current_squint, target_squint, squint_smoothing * delta)
		eyelid_overlay.material.set_shader_parameter("squint", current_squint)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and mouse_captured and not is_dead:
		rotate_y(-event.relative.x * mouse_sensitivity)

		pitch -= event.relative.y * mouse_sensitivity
		pitch = clamp(pitch, deg_to_rad(-89), deg_to_rad(89))
		head.rotation.x = pitch
		_update_head_pivot()


func _physics_process(delta: float) -> void:

	if is_dead:
		_dead_physics(delta)
		return

	dash_cooldown_timer = max(dash_cooldown_timer - delta, 0.0)
	burrow_cooldown_timer = max(burrow_cooldown_timer - delta, 0.0)   # NEW
	stealth_timer = max(stealth_timer - delta, 0.0)
	knockback_timer = max(knockback_timer - delta, 0.0)

	update_health_and_shield(delta)

	# While knocked down you can't act — you skid, then get back up.
	if is_knocked_down:
		_knockdown_physics(delta)
		return

	# NEW: burrowing — you're underground, nothing else runs until you come back out.
	if is_burrowing:
		_burrow_physics(delta)
		return
	if burrow_enabled and shadow_warp_unlocked and Input.is_action_just_pressed("burrow") and burrow_cooldown_timer <= 0.0:
		# On the ground: sink into it. In the air against a wall (clinging or touching it): phase into the wall.
		var burrow_wall := Vector3.ZERO
		if not is_on_floor() and burrow_into_walls:
			burrow_wall = _burrow_wall_normal()
		if is_on_floor() or burrow_wall != Vector3.ZERO:
			_start_burrow(burrow_wall)
			if is_burrowing:
				return

	# Rolling into a wall kicks you off it (checked before wall-cling so cling can't steal the roll).
	if is_dashing and is_rolling and roll_wall_bounce and is_on_wall():
		_try_roll_wall_bounce()

	# SWIMMING: in deep water you swim (water.gd drives the movement), you never run along the floor underneath.
	if in_water:
		_water_physics(delta)
		return

	if is_sliding:
		is_crouching = true

	if is_crouching and not is_sliding:
		is_sprinting = false

	handle_crouch(delta)

	if Input.is_action_just_pressed("sprint") and not is_crouching:
		if is_sprinting:
			is_sprinting = false
		elif stamina > min_stamina_to_sprint:
			is_sprinting = true

	var input_dir := Input.get_vector(
		"move_left",
		"move_right",
		"move_forward",
		"move_back"
	)

	# Double-tap roll request (buffered briefly so a slightly-early tap still counts).
	roll_buffer_timer = max(roll_buffer_timer - delta, 0.0)
	if roll_request_pending:
		if roll_buffer_timer <= 0.0:
			roll_request_pending = false
		elif not is_dashing and dash_cooldown_timer <= 0.0 and stamina >= dash_stamina_cost:
			start_dash(true, roll_request_dir)
			roll_request_pending = false

	if Input.is_action_just_pressed("dash") and dash_cooldown_timer <= 0.0 and stamina >= dash_stamina_cost:
		start_dash()

	var flat_speed := Vector2(velocity.x, velocity.z).length()

	if Input.is_action_just_pressed("crouch") \
	and is_on_floor() \
	and not is_sliding \
	and not is_dashing \
	and flat_speed > 4.0 \
	and (is_sprinting or slide_from_walk) \
	and input_dir.length() > 0.5:
		start_slide()

	elif Input.is_action_just_pressed("crouch") and is_on_floor() and not is_sliding and not is_dashing:
		is_crouching = !is_crouching

	# Crouch in mid-air = ground slam
	if Input.is_action_just_pressed("crouch") and not is_on_floor() and not is_slamming and not is_dashing and not in_water:
		start_slam()

	# "and not is_dashing" — a roll no longer gets frozen in place by wall cling.
	if wall_cling_enabled and is_on_wall() and not is_on_floor() and not is_wall_clinging and not is_sliding and not is_slamming and not is_dashing and not in_water and velocity.y < 0.0:
		var cling_n := _find_cling_wall()
		if cling_n != Vector3.ZERO:
			is_wall_clinging = true
			wall_cling_normal = cling_n
			_cling_lost = 0.0

	if is_wall_clinging and is_on_floor():
		is_wall_clinging = false

	if not is_on_floor():
		if is_wall_clinging:
			velocity = Vector3.ZERO
		elif is_slamming:
			pass  # slam sets its own vertical speed below
		else:
			var g := get_gravity() * delta
			if velocity.y < 0.0:
				g *= fall_gravity_mult
			if is_dashing and roll_is_air:
				g *= air_roll_gravity_mult
			velocity += g

	var direction := (transform.basis * Vector3(input_dir.x, 0, input_dir.y)).normalized()

	# ---- Sprint ramp-up: takes sprint_ramp_time to reach full sprint speed ----
	# sprint_input = you're sprinting and moving; the ramp only builds on the ground but is HELD
	# (not reset) in the air, so you keep full sprint speed through a jump instead of dropping to a walk.
	var sprint_input := is_sprinting and not is_crouching and not is_sliding and direction.length() > 0.1
	if sprint_input and is_on_floor():
		sprint_ramp = min(sprint_ramp + delta / sprint_ramp_time, 1.0)
	elif sprint_input and not is_on_floor():
		pass
	else:
		sprint_ramp = max(sprint_ramp - delta / (sprint_ramp_time * 0.5), 0.0)

	# ---- Stamina ----
	# Drains while sprinting. Jumps take a one-time chunk (see _spend_jump_stamina). Touching or clinging to a wall
	# in the air refills it fast, with an instant burst on first contact. Otherwise it regens after a short delay.
	var wall_contact := not is_on_floor() and (is_on_wall() or is_wall_clinging)
	wall_hit_cooldown_timer = max(wall_hit_cooldown_timer - delta, 0.0)

	if wall_contact:
		if not was_wall_contact and wall_hit_cooldown_timer <= 0.0:
			stamina = min(stamina + wall_hit_stamina_burst, max_stamina)
			wall_hit_cooldown_timer = wall_hit_cooldown
		stamina = min(stamina + wall_stamina_regen_rate * delta, max_stamina)
		stamina_regen_timer = 0.0
		stats_changed.emit()
	elif sprint_input:
		stamina = max(stamina - stamina_drain_rate * delta, 0.0)
		stamina_regen_timer = stamina_regen_delay
		stats_changed.emit()
	else:
		stamina_regen_timer = max(stamina_regen_timer - delta, 0.0)
		if stamina_regen_timer <= 0.0:
			var prev_stamina := stamina
			stamina = min(stamina + stamina_regen_rate * delta, max_stamina)
			if stamina != prev_stamina:
				stats_changed.emit()
	was_wall_contact = wall_contact

	# Out of stamina = you stop running. A slide in progress is NOT touched, so it carries on until its momentum
	# dies or you end it yourself. Any extra speed fades slowly on its own (ground_overspeed_decel).
	if is_sprinting and stamina <= 0.0:
		is_sprinting = false

	if is_dashing:
		dash_timer -= delta

		if is_rolling:
			# Roll surges forward then settles (see _roll_speed_at); roll_progress also drives FOV / camera.
			roll_progress = clampf(1.0 - dash_timer / maxf(roll_duration, 0.01), 0.0, 1.0)
			var roll_spd := _roll_speed_at(roll_progress)
			velocity.x = dash_direction.x * roll_spd
			velocity.z = dash_direction.z * roll_spd
			# velocity.y is left alone: on the ground it stays put, in the air gravity keeps acting.
		else:
			# Plain dash: full speed at launch, easing down to the exit speed so it doesn't snap when it ends.
			var dash_progress := clampf(1.0 - dash_timer / maxf(dash_duration, 0.01), 0.0, 1.0)
			var dash_spd := dash_speed * lerpf(1.0, dash_exit_momentum, smoothstep(0.0, 1.0, dash_progress))
			velocity = dash_direction * dash_spd

		if dash_timer <= 0.0:
			_end_dash()

	elif is_wall_clinging:
		# Move freely over the wall: left / right slide along it, forward climbs, back climbs down. The gentle push
		# into the wall keeps you touching it (the cling is re-checked after the move, see below).
		var tangent := Vector3.UP.cross(wall_cling_normal)
		tangent = tangent.normalized() if tangent.length() > 0.01 else Vector3.ZERO
		var world_in := transform.basis * Vector3(input_dir.x, 0.0, input_dir.y)
		velocity = tangent * world_in.dot(tangent) * wall_cling_move_speed \
			+ Vector3.UP * (-input_dir.y) * wall_cling_climb_speed \
			- wall_cling_normal * wall_cling_stick

	elif is_slamming:
		velocity.x = move_toward(velocity.x, 0.0, slam_air_drag * delta)
		velocity.z = move_toward(velocity.z, 0.0, slam_air_drag * delta)
		velocity.y = -slam_speed

	else:

		if is_sliding:
			slide_timer -= delta

			var slope_factor := 1.0
			if is_on_floor():
				var n = get_floor_normal()
				var slope = rad_to_deg(acos(n.dot(Vector3.UP)))
				if slope > 5.0:
					slope_factor = 1.0 + (slope / 45.0) * slope_slide_boost

			slide_speed -= slide_friction * delta
			slide_speed = max(slide_speed, 0.0)

			velocity.x = slide_direction.x * slide_speed * slope_factor
			velocity.z = slide_direction.z * slide_speed * slope_factor

			if slide_timer <= 0.0 or slide_speed < 2.0:
				stop_slide()

		else:
			var current_speed = speed

			# Direction relative to facing: 1 = straight forward, -1 = straight backward.
			var move_dot := 0.0
			if direction.length() > 0.01:
				move_dot = direction.dot(-transform.basis.z)

			var dir_mult := 1.0
			if move_dot < -0.3:
				dir_mult = backpedal_speed_mult
			elif absf(move_dot) < 0.6:
				dir_mult = strafe_speed_mult

			if is_crouching:
				current_speed = crouch_speed * dir_mult
			elif is_sprinting:
				# Fatigue: speed tapers off as stamina runs low instead of hard-cutting
				var stamina_ratio: float = stamina / max_stamina
				var stamina_mult: float = lerp(
					low_stamina_speed_mult,
					1.0,
					clampf(stamina_ratio / stamina_taper_ratio, 0.0, 1.0)
				)

				var target_sprint_speed: float = sprint_speed * dir_mult * stamina_mult
				current_speed = lerp(speed * dir_mult, target_sprint_speed, sprint_ramp)
			else:
				current_speed = speed * dir_mult

			# Slope handling: running uphill is slower, downhill is faster.
			if is_on_floor() and direction.length() > 0.01:
				var floor_normal := get_floor_normal()
				var slope_deg := rad_to_deg(acos(clampf(floor_normal.dot(Vector3.UP), -1.0, 1.0)))
				if slope_deg > 3.0:
					var downhill_dir := Vector3(floor_normal.x, 0, floor_normal.z).normalized()
					var uphill_dir := -downhill_dir
					var uphill_amount := direction.dot(uphill_dir)  # 1 = straight uphill, -1 = straight downhill
					var slope_ratio := clampf(slope_deg / 45.0, 0.0, 1.0)

					if uphill_amount > 0.0:
						current_speed *= 1.0 - uphill_amount * slope_ratio * uphill_slowdown_strength
					else:
						current_speed *= 1.0 + (-uphill_amount) * slope_ratio * downhill_speedup_strength

			# Momentum: if reversing direction sharply, brake hard first.
			var horizontal_vel := Vector2(velocity.x, velocity.z)
			var desired_dir2 := Vector2(direction.x, direction.z)
			var vel_dot := 0.0
			if horizontal_vel.length() > 0.3 and desired_dir2.length() > 0.01:
				vel_dot = horizontal_vel.normalized().dot(desired_dir2.normalized())

			# While being knocked back, you have much less control for a moment.
			var control := 0.15 if knockback_timer > 0.0 else 1.0

			var wish: Vector2 = desired_dir2 * current_speed
			var cur_speed := horizontal_vel.length()

			if is_on_floor():
				var accel := ground_accel
				if vel_dot < turn_brake_dot_threshold:
					accel = ground_decel * turn_brake_mult
				elif cur_speed > current_speed and vel_dot > 0.0:
					# Carrying extra speed (from a jump/dash/slide): let it fade slowly
					# instead of snapping straight back down to run speed.
					accel = ground_overspeed_decel
				accel *= control

				if direction:
					horizontal_vel = horizontal_vel.move_toward(wish, accel * delta)
				else:
					horizontal_vel = horizontal_vel.move_toward(Vector2.ZERO, ground_decel * control * delta)
			elif direction:
				# In the air there's no friction, so momentum carries. You can steer, and build speed up
				# to your run speed, but you never get slowed down below the speed you jumped with.
				var air_a := air_accel * control
				if cur_speed <= current_speed:
					horizontal_vel = horizontal_vel.move_toward(wish, air_a * delta)
				else:
					horizontal_vel = (horizontal_vel + desired_dir2.normalized() * air_a * delta).limit_length(cur_speed)

			velocity.x = horizontal_vel.x
			velocity.z = horizontal_vel.y

	if Input.is_action_just_pressed("jump"):

		if is_on_floor():
			if is_dashing:
				_end_dash()   # jumping out of a dash/roll carries its momentum

			var final_jump := jump_velocity

			if is_sprinting:
				final_jump *= sprint_jump_boost

			if is_sliding:
				final_jump *= slide_jump_boost

				var horiz := Vector2(velocity.x, velocity.z)
				horiz *= slide_exit_speed_boost
				velocity.x = horiz.x
				velocity.z = horiz.y
				stop_slide()   # end the slide so the boosted speed carries through the air

			velocity.y = max(velocity.y, final_jump)
			_spend_jump_stamina()

		elif is_wall_clinging:
			is_wall_clinging = false

			var wall_normal = wall_cling_normal
			velocity += wall_normal * wall_jump_speed_scale

			var horizontal_speed = Vector2(velocity.x, velocity.z).length()

			var up_boost = clamp(
				horizontal_speed * 0.22 * wall_jump_up_boost,
				min_wall_jump_up * wall_jump_up_boost,
				max_wall_jump_up * wall_jump_up_boost
			)

			velocity.y = up_boost
			velocity += -transform.basis.z * wall_jump_speed_scale

		elif is_on_wall():
			var wall_normal = get_wall_normal()

			velocity += wall_normal * wall_jump_speed_scale

			var horizontal_speed = Vector2(velocity.x, velocity.z).length()

			var up_boost = clamp(
				horizontal_speed * 0.22 * wall_jump_up_boost,
				min_wall_jump_up * wall_jump_up_boost,
				max_wall_jump_up * wall_jump_up_boost
			)

			velocity.y = up_boost
			velocity += -transform.basis.z * wall_jump_speed_scale

	if is_on_floor():
		if not was_on_floor:
			if velocity.length() > speed:
				velocity.x *= bhop_speed_boost
				velocity.z *= bhop_speed_boost

				var h_vel := Vector2(velocity.x, velocity.z)
				h_vel = h_vel.limit_length(max_bhop_speed)
				velocity.x = h_vel.x
				velocity.z = h_vel.y

		if auto_bhop and Input.is_action_pressed("jump"):
			if velocity.y < jump_velocity:
				_spend_jump_stamina()   # an auto-hop is a jump too (skipped if a normal jump already paid this frame)
			velocity.y = max(velocity.y, jump_velocity)

	was_on_floor = is_on_floor()

	move_and_slide()

	# Clinging: follow the wall's shape as you move along it, and let go once you are no longer touching it.
	if is_wall_clinging:
		var still_n := _find_cling_wall()
		if still_n != Vector3.ZERO:
			wall_cling_normal = still_n
			_cling_lost = 0.0
		else:
			_cling_lost += delta
			if _cling_lost >= wall_cling_lose_time:
				is_wall_clinging = false

	# Landed before finishing an air roll. If there was enough airtime to finish it, you botch it and tumble.
	# If the hop was too short to ever finish it, the roll simply ends on landing and you keep your speed.
	if is_dashing and is_rolling and roll_is_air and is_on_floor() \
	and roll_progress < air_roll_complete_progress:
		if roll_can_botch:
			_start_knockdown()
		else:
			_end_dash()

	if is_slamming and is_on_floor():
		_slam_impact()

	# Fell off the map = dead (then respawns like any other death).
	if global_position.y < kill_height:
		die(void_respawn_delay)

	update_fov(delta)
	update_camera_tilt(delta)
	apply_headbob(delta)


## While swimming: no running, sliding, sprinting or stepping bob. water.gd sets the velocity (floating, swimming, diving);
## this only applies it, keeps the body upright, and lets the stamina come back.
func _water_physics(delta: float) -> void:
	is_sprinting = false
	is_crouching = false
	is_sliding = false
	is_wall_clinging = false
	is_slamming = false
	sprint_ramp = 0.0
	handle_crouch(delta)
	stamina = minf(stamina + stamina_regen_rate * delta, max_stamina)
	was_on_floor = false
	move_and_slide()
	if global_position.y < kill_height:
		die(void_respawn_delay)
	# Swimming view: a slow rocking on the water, and a roll and dip with each stroke while you move.
	var sv := Vector2(velocity.x, velocity.z).length() + absf(velocity.y) * 0.5
	var sk := clampf(sv / 3.0, 0.0, 1.0)
	_swim_phase = fposmod(_swim_phase + delta * (0.3 + 0.6 * sk), 1.0)
	var stroke := sin(TAU * _swim_phase)
	var dip := sin(TAU * _swim_phase * 2.0)
	_bob_roll = stroke * deg_to_rad(3.0) * sk
	update_fov(delta)
	update_camera_tilt(delta)
	var swim_off := Vector3(stroke * 0.025 * sk, dip * (0.02 + 0.025 * sk) + sin(TAU * _swim_phase * 0.5) * 0.012, 0.0)
	camera.position = camera.position.lerp(base_camera_pos + swim_off, 1.0 - exp(-10.0 * delta))
	if not restore_camera_pitch:
		camera.rotation.x = lerpf(camera.rotation.x, base_camera_rot_x - deg_to_rad(3.0) * sk * (0.5 + 0.5 * dip), 1.0 - exp(-8.0 * delta))


# -------------------------
# BURROW (E) — NEW
# -------------------------
## The horizontal normal of the wall you are clinging to or touching in the air (zero if none).
func _burrow_wall_normal() -> Vector3:
	if is_wall_clinging and wall_cling_normal != Vector3.ZERO:
		return wall_cling_normal
	if is_on_wall():
		return _find_cling_wall()
	return Vector3.ZERO


func _start_burrow(wall_n: Vector3 = Vector3.ZERO) -> void:
	# Up against a wall (and facing it): shadow travel goes THROUGH the wall and comes out the far side with a front flip.
	# The portal opens where you are LOOKING on the collision (ground or wall); the shadow never passes through walls.
	var exit := _burrow_pick_exit()
	if exit.is_empty():
		return   # nowhere clear to come out: nothing happens, no cooldown spent
	burrow_front_flip = exit.get("front", false)
	burrow_exit = exit["pos"]
	burrow_exit.y = maxf(burrow_exit.y, _terrain_height(burrow_exit.x, burrow_exit.z, burrow_exit.y))
	burrow_look = exit["look"]
	burrow_start = global_position
	burrow_surface_y = _burrow_surface_height()
	burrow_enter_wall = wall_n != Vector3.ZERO
	var enter_point := burrow_start
	if burrow_enter_wall:
		burrow_enter_dir = -wall_n
		burrow_surface_y = burrow_start.y - 6.0          # (no ground to hold the camera at: you are going into a wall)
		# Where on the wall you go in: a ray from chest height straight into it.
		var wq := PhysicsRayQueryParameters3D.create(burrow_start + Vector3.UP * 0.9, burrow_start + Vector3.UP * 0.9 + burrow_enter_dir * 2.0)
		wq.exclude = [get_rid()]
		wq.collision_mask = weapon_clip_mask
		var wh := get_world_3d().direct_space_state.intersect_ray(wq)
		enter_point = (wh.position as Vector3) if not wh.is_empty() else burrow_start + Vector3.UP * 0.9 + burrow_enter_dir * 0.5
	burrow_wall_exit = exit.get("wall", false)
	burrow_travel_to = burrow_exit
	if burrow_wall_exit:
		burrow_wall_face = exit["face"]
		burrow_wall_dir = exit["dir"]
		burrow_wall_y0 = exit["y0"]
		burrow_wall_portal = exit.get("portal", burrow_wall_face + Vector3.UP)
		burrow_wall_fly = Vector2(burrow_exit.x - burrow_wall_face.x, burrow_exit.z - burrow_wall_face.z).length()
		var emb: Vector3 = burrow_wall_face - burrow_wall_dir * 2.0     # just inside the wall behind its far face
		burrow_travel_to = Vector3(emb.x, _terrain_height(emb.x, emb.z, burrow_start.y), emb.z)
	_saved_cam_near = camera.near
	camera.near = 0.02   # so the ground right in front of your face is never clipped away (restored when you come out)

	# Which way to face when you come out (toward the enemy, or the way you were already facing).
	burrow_yaw = rotation.y
	if burrow_look != null:
		var dir: Vector3 = burrow_look - burrow_exit
		dir.y = 0.0
		if dir.length() > 0.1:
			burrow_yaw = atan2(-dir.x, -dir.z)
	if exit.has("yaw"):
		burrow_yaw = exit["yaw"]

	is_dashing = false
	is_rolling = false
	roll_is_air = false
	is_sliding = false
	is_slamming = false
	is_wall_clinging = false
	is_sprinting = false
	velocity = Vector3.ZERO

	is_burrowing = true
	burrow_phase = 1
	burrow_timer = burrow_sink_time
	stealth_timer = burrow_stealth_time
	burrow_crossed = false

	# Shadow effect: a dark pool opens under your feet while you leap, and you dive into it.
	if burrow_shadow_enabled:
		if burrow_enter_wall:
			# An upright dark portal opens on the wall where you grab it, and you dive in.
			_spawn_shadow_pool(enter_point - burrow_enter_dir * 0.06, 0.25, 1.3, burrow_sink_time * burrow_time_scale, 0.15, 0.5, -burrow_enter_dir)
			_spawn_shadow_burst(enter_point - burrow_enter_dir * 0.3, 22)
		else:
			_spawn_shadow_pool(Vector3(burrow_start.x, burrow_surface_y + burrow_shadow_lift, burrow_start.z), 0.25, 1.3, burrow_sink_time * burrow_time_scale, 0.15, 0.5, get_floor_normal())
			_spawn_shadow_burst(burrow_start, 22)
	burrow_started.emit()


func _burrow_physics(delta: float) -> void:
	_clear_roll_cam_offset()
	velocity = Vector3.ZERO
	invuln_timer = maxf(invuln_timer, 0.2)       # can't be hurt while underground
	stealth_timer = burrow_stealth_time          # enemies can't see or hear you while you're gone
	burrow_timer -= delta / maxf(burrow_time_scale, 0.1)   # bigger time_scale = slower animation

	if burrow_phase == 1:
		# Sinking: fall face first into the ground (no hop, no flip).
		var t := 1.0 - clampf(burrow_timer / maxf(burrow_sink_time, 0.01), 0.0, 1.0)
		if burrow_enter_wall:
			# Phasing into a wall: you turn to face it and sink straight into it, the view going dark as your eyes reach the surface.
			global_position = burrow_start + burrow_enter_dir * burrow_depth * (t * t)
			rotation.y = lerp_angle(rotation.y, atan2(-burrow_enter_dir.x, -burrow_enter_dir.z), 1.0 - exp(-12.0 * delta))
			camera.rotation.x = base_camera_rot_x
			_burrow_fov(normal_fov - 14.0, delta)
			burrow_cam_lift = 0.0
			_update_head_pivot()
			var wall_dark := smoothstep(0.1, 0.9, t * t * burrow_depth)
			_set_shadow_cover(wall_dark, wall_dark >= 0.99)
		else:
			global_position = burrow_start + Vector3.DOWN * burrow_depth * (t * t)
			camera.rotation.x = base_camera_rot_x - deg_to_rad(burrow_dive_degrees) * pow(t, 1.5)
			_burrow_fov(normal_fov - 14.0, delta)
			_pin_camera_to_surface(burrow_surface_y)             # the camera stops here, on the shadow at the found ground height
			var touch_cover := _eye_cover(burrow_surface_y, burrow_camera_hold + 0.11, burrow_camera_hold + 0.01)
			_set_shadow_cover(touch_cover, touch_cover >= 0.99)   # black the instant the camera touches the surface (no easing)
		if not burrow_crossed and t * t * burrow_depth > 0.3:
			# You've gone down through the surface: the gun disappears.
			burrow_crossed = true
			_set_weapon_visible(false)
		if burrow_timer <= 0.0:
			_set_weapon_visible(false)
			burrow_phase = 2
			burrow_timer = maxf(burrow_travel_time, 0.01)
			_begin_shadow_travel()
	elif burrow_phase == 2:
		# Racing underground as a shadow: a dark streak zips across the ground to the exit spot.
		var t2 := 1.0 - clampf(burrow_timer / maxf(burrow_travel_time, 0.01), 0.0, 1.0)
		var te := t2 * t2 * (3.0 - 2.0 * t2)
		var along := burrow_start.lerp(burrow_travel_to, te)
		var under := Vector3.DOWN * burrow_depth
		if burrow_enter_wall:
			under = (burrow_enter_dir * burrow_depth).lerp(under, smoothstep(0.0, 0.5, t2))   # from inside the wall, down to travelling level
		global_position = along + under
		var dive_r := deg_to_rad(burrow_dive_degrees) * (smoothstep(0.0, 0.5, t2) if burrow_enter_wall else 1.0)
		_pin_camera_to_surface(lerpf(burrow_surface_y, burrow_travel_to.y, te))
		rotation.y = lerp_angle(rotation.y, burrow_yaw, 1.0 - exp(-14.0 * delta))
		_burrow_fov(normal_fov + 26.0, delta)
		# Stay tipped forward, then start winding the flip up gently (it speeds up from standing still, so the exit has no jolt).
		if burrow_wall_exit:
			# Leaving a wall HEAD FIRST: level out from the dive so you shoot out of the wall head-first, looking where you're flying.
			camera.rotation.x = base_camera_rot_x - dive_r * (1.0 - smoothstep(0.0, 0.8, t2))
		elif burrow_front_flip:
			camera.rotation.x = base_camera_rot_x - dive_r   # keeps tipping forward: the front flip carries straight on from the dive
		else:
			camera.rotation.x = base_camera_rot_x - dive_r + deg_to_rad(burrow_preroll_degrees) * smoothstep(0.45, 1.0, t2)
		_set_shadow_cover(1.0)   # completely black while travelling
		_update_shadow_travel(along)
		if burrow_timer <= 0.0:
			rotation.y = burrow_yaw
			_end_shadow_travel()
			if burrow_wall_exit:
				# Now inside the wall, right behind its far face, at the height you burst out at.
				var emb2: Vector3 = burrow_wall_face - burrow_wall_dir * 2.0
				global_position = Vector3(emb2.x, burrow_wall_y0, emb2.z)
				if burrow_shadow_enabled:
					_spawn_shadow_pool(burrow_wall_portal + burrow_wall_dir * 0.06, 0.3, 1.9, 0.3, 0.45, 0.6, burrow_wall_dir)   # a big upright portal opens on the wall face where you looked
					_spawn_shadow_pool(burrow_wall_portal + burrow_wall_dir * 0.1, 0.2, 1.1, 0.25, 0.4, 0.6, burrow_wall_dir)
					_spawn_shadow_burst(burrow_wall_portal + burrow_wall_dir * 0.3 - Vector3.UP * 0.5, 45)
			else:
				global_position = burrow_exit + Vector3.DOWN * burrow_depth
				if burrow_shadow_enabled:
					_spawn_shadow_pool(burrow_exit + Vector3.UP * burrow_shadow_lift, 0.4, 1.4, 0.2, 0.15, 0.6)
					_spawn_shadow_burst(burrow_exit, 34)
			burrow_phase = 3
			burrow_timer = burrow_rise_time
	else:
		# Rising: come up out of the ground as the view snaps back to normal.
		var t3 := 1.0 - clampf(burrow_timer / maxf(burrow_rise_time, 0.01), 0.0, 1.0)
		# One smooth launch arc: starts underground, shoots out of the ground early, peaks, then comes down to the exit spot.
		# The time is eased (smoothstep) so you accelerate up out of the ground instead of being fired from a standstill,
		# and you settle onto the exit spot instead of thumping down.
		var wall_cover := 1.0
		if burrow_wall_exit:
			# FLY OUT OF THE WALL: burst out of the wall's far face (fast at first, then slowing), arc through the air
			# and land on the ground beyond it.
			var ew := 1.0 - (1.0 - t3) * (1.0 - t3)
			var along_d := lerpf(-2.0, burrow_wall_fly, ew)                      # distance past the wall face (negative = still inside the wall)
			var hp: Vector3 = burrow_wall_face + burrow_wall_dir * along_d
			var yy := lerpf(burrow_wall_y0, burrow_exit.y, t3 * t3) + burrow_wall_arc * sin(PI * t3)
			global_position = Vector3(hp.x, yy, hp.z)
			_pin_camera_to_surface(burrow_exit.y)
			wall_cover = 1.0 - smoothstep(0.1, 0.7, along_d)                      # vision returns as your eyes come out of the wall
			if along_d >= 0.0:
				_set_weapon_visible(true)
		else:
			var w := smoothstep(0.0, 1.0, t3)
			var c := burrow_depth / clampf(burrow_launch_frac, 0.05, 0.6)
			var h := -burrow_depth + (c + burrow_depth) * w - c * w * w
			global_position = burrow_exit + Vector3.UP * h
			_pin_camera_to_surface(burrow_exit.y)
			if h >= 0.0:
				_set_weapon_visible(true)   # you're out of the ground: the gun reappears
		# The flip carries on from the dive and is fastest at the start (ease-out), so you're already
		# well over (looking up) by the time you break out of the ground, and finish level at the top of the arc.
		var spin := smoothstep(0.0, 1.0, pow(t3, 0.7))
		var start_ang := -deg_to_rad(burrow_dive_degrees) + deg_to_rad(burrow_preroll_degrees)
		var end_ang := TAU
		if burrow_front_flip:
			start_ang = -deg_to_rad(burrow_dive_degrees)   # a FRONT flip: keep rotating forward the same way the dive tipped you
			if burrow_wall_exit:
				start_ang = 0.0                        # out of a wall you leave head first (level), then tumble forward
			end_ang = -TAU
		camera.rotation.x = base_camera_rot_x + lerpf(start_ang, end_ang, spin)
		_burrow_fov(normal_fov + 12.0 * sin(PI * t3), delta, 6.0)
		if burrow_wall_exit:
			_set_shadow_cover(wall_cover)
		else:
			_set_shadow_cover(_eye_cover(burrow_exit.y, 0.4 + (burrow_camera_hold - 0.05), 0.1 + (burrow_camera_hold - 0.05)))   # vision comes back as soon as your eyes are out of the ground
		if burrow_timer <= 0.0:
			camera.rotation.x = base_camera_rot_x
			camera.rotation.z = 0.0
			_set_weapon_visible(true)
			_restore_camera_near()
			burrow_cam_lift = 0.0
			_update_head_pivot()
			_set_shadow_cover(0.0, true)
			global_position = burrow_exit + Vector3.UP * 0.05
			is_burrowing = false
			burrow_phase = 0
			burrow_cooldown_timer = burrow_cooldown
			velocity = Vector3(0.0, burrow_pop_velocity, 0.0)
			if burrow_wall_exit:
				velocity += burrow_wall_dir * burrow_wall_exit_speed   # keep moving away from the wall
			invuln_timer = maxf(invuln_timer, 0.4)
			stealth_timer = burrow_stealth_time   # enemies stay blind to you for a moment after you pop out
			was_on_floor = true   # so coming out doesn't count as a bunny-hop landing
			burrow_finished.emit()


## Holds the camera at the ground surface (just above it) while the rest of you sinks below it. The camera never goes under
## the ground, so it stops at the portal, and the world beneath can never be seen.
func _pin_camera_to_surface(ground_y: float) -> void:
	var unlifted := global_position.y + head_base_pos.y + camera.position.y   # where the eyes would be without the pin
	burrow_cam_lift = maxf(0.0, ground_y + burrow_camera_hold - unlifted)
	_update_head_pivot()


## The exact ground height at a spot, straight from your terrain script's height_at(x, z) (the same function that builds the
## visible ground and its collision). Falls back to `fallback` if no terrain node is found.
func _terrain_height(x: float, z: float, fallback: float) -> float:
	if _terrain_node == null or not is_instance_valid(_terrain_node):
		_terrain_node = null
		var root := get_tree().current_scene
		if root != null:
			for n in root.find_children("*", "Node3D", true, false):
				if n.has_method("height_at"):
					_terrain_node = n
					break
	if _terrain_node != null:
		return float(_terrain_node.call("height_at", x, z))
	return fallback


## Finds the real surface under you with a ray (not just where your feet are), ignoring enemies and anything overhead.
## The shadow is placed on this height and the camera stops at it, so the two always agree.
func _burrow_surface_height() -> float:
	var space := get_world_3d().direct_space_state
	var best := global_position.y
	var ex: Array[RID] = [get_rid()]
	for i in 5:
		var q := PhysicsRayQueryParameters3D.create(global_position + Vector3.UP * 2.5, global_position + Vector3.DOWN * 4.0)
		q.exclude = ex
		q.collision_mask = weapon_clip_mask
		var r := space.intersect_ray(q)
		if r.is_empty():
			break
		var col = r.collider
		var skip: bool = (col is Node and (col as Node).is_in_group("enemy")) or (r.position as Vector3).y > global_position.y + 1.0
		if skip:
			ex.append(r.rid)
			continue
		best = maxf(best, (r.position as Vector3).y)
		break
	# The terrain script knows the exact ground height (the same numbers that build the visible ground).
	best = maxf(best, _terrain_height(global_position.x, global_position.z, best))
	return best


func _restore_camera_near() -> void:
	if camera != null and _saved_cam_near > 0.0:
		camera.near = _saved_cam_near
	_saved_cam_near = -1.0   # only restore once per burrow, so a death outside a burrow never touches the camera


func _set_weapon_visible(v: bool) -> void:
	var w := Weapon as Node3D
	if w != null and is_instance_valid(w):
		w.visible = v


func _burrow_fov(target: float, delta: float, rate: float = 8.0) -> void:
	current_fov = lerpf(current_fov, target, 1.0 - exp(-rate * delta))
	camera.fov = current_fov


# -------------------------
# SHADOW EFFECTS (burrow)
# -------------------------

## The dark, swirling pool material used for the sink pool, the exit pool and the travelling streak.
func _make_shadow_material(on_top: bool = false) -> ShaderMaterial:
	var code := """
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, shadows_disabled;
uniform float fade = 1.0;
uniform vec4 shade_color : source_color = vec4(0.02, 0.0, 0.06, 1.0);
uniform vec4 rim_color : source_color = vec4(0.5, 0.12, 1.0, 1.0);
void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float r = length(p);
	float body = 1.0 - smoothstep(0.5, 1.0, r);
	float ang = atan(p.y, p.x) + r * 3.5 - TIME * 7.0;
	float swirl = 0.5 + 0.5 * sin(ang * 3.0);
	float rings = 0.5 + 0.5 * sin(r * 24.0 - TIME * 14.0);
	float rim = smoothstep(0.45, 0.85, r) * (1.0 - smoothstep(0.8, 1.0, r));
	vec3 col = mix(shade_color.rgb, rim_color.rgb, rim * (0.35 + 0.65 * rings));
	ALBEDO = clamp(col, vec3(0.0), vec3(0.7));
	ALPHA = clamp(body * (0.7 + 0.3 * swirl) * fade * 0.95, 0.0, 1.0);
}
"""
	var sh: Shader
	if on_top:
		if _shadow_shader_top == null:
			_shadow_shader_top = Shader.new()
			_shadow_shader_top.code = code.replace("depth_draw_never,", "depth_draw_never, depth_test_disabled,")
		sh = _shadow_shader_top
	else:
		if _shadow_shader == null:
			_shadow_shader = Shader.new()
			_shadow_shader.code = code
		sh = _shadow_shader
	var mat := ShaderMaterial.new()
	mat.shader = sh
	mat.set_shader_parameter("fade", 1.0)
	return mat


## A dark pool on the ground that opens up, holds for a moment, then fades away.
func _spawn_shadow_pool(pos: Vector3, s0: float, s1: float, grow_time: float, hold: float, fade_time: float, normal: Vector3 = Vector3.UP) -> void:
	var mat := _make_shadow_material(true)   # drawn on top of the terrain so a bump or grass can never bury it
	var mi := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(2.6, 2.6)
	mi.mesh = pm
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	get_tree().current_scene.add_child(mi)
	mi.global_position = pos
	if normal.length() > 0.5 and normal.dot(Vector3.UP) < 0.999:
		mi.quaternion = Quaternion(Vector3.UP, normal.normalized())   # lie flat against a slope instead of cutting into it
	mi.scale = Vector3(s0, 1.0, s0)

	var tw := create_tween()
	tw.tween_property(mi, "scale", Vector3(s1, 1.0, s1), maxf(grow_time, 0.01)).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	tw.tween_interval(hold)
	tw.tween_method(func(v: float): mat.set_shader_parameter("fade", v), 1.0, 0.0, fade_time)
	tw.tween_callback(mi.queue_free)


## Wisps of dark purple smoke. Callers set .emitting = true once they've positioned it.
func _make_shadow_particles(amount: int, lifetime: float, v_min: float, v_max: float, one_shot: bool, spread: float, gravity_y: float) -> CPUParticles3D:
	var p := CPUParticles3D.new()
	p.emitting = false
	p.one_shot = one_shot
	p.amount = amount
	p.lifetime = lifetime
	p.explosiveness = 0.9 if one_shot else 0.0
	p.local_coords = false
	p.direction = Vector3.UP
	p.spread = spread
	p.initial_velocity_min = v_min
	p.initial_velocity_max = v_max
	p.gravity = Vector3(0.0, gravity_y, 0.0)
	p.damping_min = 1.0
	p.damping_max = 2.5
	p.scale_amount_min = 0.7
	p.scale_amount_max = 1.5
	p.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	p.emission_sphere_radius = 0.55

	var curve := Curve.new()
	curve.add_point(Vector2(0.0, 1.0))
	curve.add_point(Vector2(1.0, 0.0))
	p.scale_amount_curve = curve

	var grad := Gradient.new()
	grad.set_color(0, Color(0.35, 0.1, 0.65, 0.8))
	grad.set_color(1, Color(0.02, 0.0, 0.05, 0.0))
	grad.add_point(0.3, Color(0.06, 0.0, 0.12, 0.85))
	p.color_ramp = grad

	var sm := SphereMesh.new()
	sm.radius = 0.1
	sm.height = 0.2
	sm.radial_segments = 8
	sm.rings = 4
	var pmat := StandardMaterial3D.new()
	pmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	pmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	pmat.vertex_color_use_as_albedo = true
	sm.material = pmat
	p.mesh = sm
	p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

	get_tree().current_scene.add_child(p)
	return p


## One burst of shadow wisps shooting up out of a spot.
func _spawn_shadow_burst(pos: Vector3, amount: int) -> void:
	var p := _make_shadow_particles(amount, 0.9, 2.5, 6.0, true, 60.0, -3.0)
	p.global_position = pos + Vector3.UP * 0.15
	p.emitting = true
	get_tree().create_timer(2.0).timeout.connect(p.queue_free)


## Starts the dark streak (a stretched pool plus a trail of wisps) that races across the ground while you're underground.
func _begin_shadow_travel() -> void:
	if not burrow_shadow_enabled:
		return
	_shadow_streak_mat = _make_shadow_material()
	_shadow_streak = MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(2.6, 2.6)
	_shadow_streak.mesh = pm
	_shadow_streak.material_override = _shadow_streak_mat
	_shadow_streak.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	get_tree().current_scene.add_child(_shadow_streak)

	var d := burrow_exit - burrow_start
	d.y = 0.0
	_shadow_streak.rotation.y = atan2(-d.x, -d.z) if d.length() > 0.1 else rotation.y
	_shadow_streak.scale = Vector3(0.8, 1.0, 1.9)   # stretched along the direction of travel

	_shadow_trail = _make_shadow_particles(40, 0.6, 0.3, 1.2, false, 25.0, 0.5)
	_shadow_trail.emitting = true
	_update_shadow_travel(burrow_start)


func _update_shadow_travel(along: Vector3) -> void:
	if _shadow_streak == null or not is_instance_valid(_shadow_streak):
		return
	var g = _find_ground(along)
	var gp: Vector3 = along
	if g != null:
		gp = g
	_shadow_streak.global_position = gp + Vector3.UP * burrow_shadow_lift
	if _shadow_trail != null and is_instance_valid(_shadow_trail):
		_shadow_trail.global_position = gp + Vector3.UP * (burrow_shadow_lift + 0.1)


func _end_shadow_travel() -> void:
	if _shadow_streak != null and is_instance_valid(_shadow_streak):
		var s := _shadow_streak
		var m := _shadow_streak_mat
		var tw := create_tween()
		tw.tween_method(func(v: float): m.set_shader_parameter("fade", v), 1.0, 0.0, 0.3)
		tw.tween_callback(s.queue_free)
	_shadow_streak = null
	_shadow_streak_mat = null
	if _shadow_trail != null and is_instance_valid(_shadow_trail):
		_shadow_trail.emitting = false
		get_tree().create_timer(1.0).timeout.connect(_shadow_trail.queue_free)
	_shadow_trail = null


## True if nothing solid (other than that enemy) is between the camera and the enemy's chest.
func _burrow_can_see(en: Node3D, from: Vector3) -> bool:
	var space := get_world_3d().direct_space_state
	var to: Vector3 = en.global_position + Vector3.UP * 1.0
	var ex: Array[RID] = [get_rid()]
	for i in 4:
		var q := PhysicsRayQueryParameters3D.create(from, to)
		q.exclude = ex
		q.collision_mask = weapon_clip_mask
		var r := space.intersect_ray(q)
		if r.is_empty():
			return true
		var col = r.collider
		if col == en or (col is Node and (col as Node).is_in_group("enemy")):
			return true
		return false
	return true


## The horizontal direction INTO the wall you are up against and facing (zero if there is none).
func _burrow_wall_direction() -> Vector3:
	var fwd := -global_transform.basis.z
	fwd.y = 0.0
	if fwd.length() < 0.1:
		return Vector3.ZERO
	fwd = fwd.normalized()
	var space := get_world_3d().direct_space_state
	for h: float in [0.5, 1.2]:                       # knee height and chest height
		var from: Vector3 = global_position + Vector3.UP * h
		var q := PhysicsRayQueryParameters3D.create(from, from + fwd * burrow_wall_reach)
		q.exclude = [get_rid()]
		q.collision_mask = weapon_clip_mask
		var r := space.intersect_ray(q)
		if r.is_empty():
			continue
		var col = r.collider
		if col is Node and (col as Node).is_in_group("enemy"):
			continue
		var n: Vector3 = r.normal
		if absf(n.y) > 0.5:
			continue                                   # a floor or gentle slope, not a wall
		n.y = 0.0
		if n.length() > 0.1:
			return -n.normalized()
	if is_on_wall():
		var wn := get_wall_normal()
		wn.y = 0.0
		if wn.length() > 0.1 and fwd.dot(-wn.normalized()) > 0.3:
			return -wn.normalized()
	return Vector3.ZERO


## True if nothing solid (other than an enemy) overlaps a small ball at this point.
func _burrow_point_is_free(p: Vector3) -> bool:
	var shape := SphereShape3D.new()
	shape.radius = 0.3
	var q := PhysicsShapeQueryParameters3D.new()
	q.shape = shape
	q.transform = Transform3D(Basis(), p)
	q.collision_mask = weapon_clip_mask
	q.exclude = [get_rid()]
	for h in get_world_3d().direct_space_state.intersect_shape(q, 4):
		var c = h.collider
		if c == null or (c is Node and (c as Node).is_in_group("enemy")):
			continue
		return false
	return true


## Works out where you burst out of the wall: walks straight through it (from the face you're touching) until it finds
## open space, which is the wall's far face, then picks a spot on the ground beyond it to land on.
func _burrow_pick_wall_exit(d: Vector3) -> Dictionary:
	var space := get_world_3d().direct_space_state
	var origin: Vector3 = global_position + Vector3.UP * 1.0
	var q := PhysicsRayQueryParameters3D.create(origin, origin + d * (burrow_wall_reach + 0.5))
	q.exclude = [get_rid()]
	q.collision_mask = weapon_clip_mask
	var hit := space.intersect_ray(q)
	if hit.is_empty():
		return {}
	var near: Vector3 = hit.position
	var face := Vector3.ZERO
	var found := false
	var t := 0.5
	while t <= burrow_wall_max_thickness:
		var p := Vector3(near.x, origin.y, near.z) + d * t
		if _burrow_point_is_free(p) and _burrow_point_is_free(p + d * 0.6):
			face = p
			found = true
			break
		t += 0.5
	if not found:
		return {}
	var y0 := maxf(_terrain_height(face.x, face.z, global_position.y), global_position.y) + 0.3
	for fly: float in [burrow_wall_fly_distance, 5.0, 3.0, 9.0]:
		var spot: Vector3 = face + d * fly
		var ground = _find_ground(spot)
		if ground != null and _spot_is_clear(ground) and ground.y < y0 + 4.0:
			return {"pos": ground, "look": null, "yaw": atan2(-d.x, -d.z), "front": true, "wall": true, "face": face, "dir": d, "y0": y0}
	return {}


## Fires a ray from the camera along where you're looking. Wherever it hits the collision mesh is where the portal opens:
## on the ground you come out of the ground there; on a wall you burst out of that wall face and fly away from it.
func _burrow_pick_look_exit() -> Dictionary:
	var space := get_world_3d().direct_space_state
	var from := camera.global_position
	var fwd := -camera.global_transform.basis.z
	var to := from + fwd * burrow_look_range
	var ex: Array[RID] = [get_rid()]
	var hit := {}
	for i in 6:
		var q := PhysicsRayQueryParameters3D.create(from, to)
		q.exclude = ex
		q.collision_mask = weapon_clip_mask
		var r := space.intersect_ray(q)
		if r.is_empty():
			return {}
		var col = r.collider
		if col is Node and (col as Node).is_in_group("enemy"):
			ex.append(r.rid)
			continue
		hit = r
		break
	if hit.is_empty():
		return {}
	var p: Vector3 = hit.position
	var n: Vector3 = hit.normal
	if n.y < -0.5:
		return {}                                           # a ceiling: nothing to come out of
	if n.y >= 0.5:
		# Ground (or a gentle slope): come out of the ground at the spot you're looking at.
		var g = _find_ground(p)
		var gp: Vector3 = p
		if g != null:
			gp = g
		if _spot_is_clear(gp):
			return {"pos": gp, "look": null}
		return {}
	# A wall: the portal opens on its face and you fly out along its normal.
	var d := Vector3(n.x, 0.0, n.z)
	if d.length() < 0.1:
		return {}
	d = d.normalized()
	var face := p + d * 0.05
	var y0 := maxf(_terrain_height(face.x, face.z, global_position.y), p.y - 1.0) + 0.3
	for fly: float in [burrow_wall_fly_distance, 5.0, 3.0, 9.0]:
		var spot: Vector3 = face + d * fly
		var ground = _find_ground(spot)
		# Land on the ground there, and the flight path must be open (nothing between the portal and the landing).
		if ground != null and _spot_is_clear(ground) and ground.y < y0 + 4.0 and _burrow_point_is_free(face + d * 1.0 + Vector3.UP * (y0 + 0.9 - face.y)):
			return {"pos": ground, "look": null, "yaw": atan2(-d.x, -d.z), "front": true, "wall": true, "face": face, "dir": d, "y0": y0, "portal": p}
	return {}


## Picks where to come out: behind the nearest living enemy, otherwise where you're looking, otherwise straight ahead.
func _burrow_pick_exit() -> Dictionary:
	# The jump only goes to an enemy you are LOOKING at (inside the aim cone, with a clear line of sight to it).
	# Otherwise you go the way you're looking.
	var nearest: Node3D = null
	var best_ang := burrow_aim_degrees
	var cam_pos := camera.global_position
	var cam_fwd := -camera.global_transform.basis.z
	for e in get_tree().get_nodes_in_group("enemy"):
		var en := e as Node3D
		if en == null or e.get("is_dead") == true:
			continue
		var to_e: Vector3 = (en.global_position + Vector3.UP * 1.0) - cam_pos
		var dist := to_e.length()
		if dist > burrow_enemy_range or dist < 1.0:
			continue
		var ang := rad_to_deg(cam_fwd.angle_to(to_e.normalized()))
		if ang < best_ang and _burrow_can_see(en, cam_pos):
			best_ang = ang
			nearest = en

	if nearest != null:
		var behind := nearest.global_transform.basis.z   # enemies face -Z, so +Z is behind them
		behind.y = 0.0
		behind = behind.normalized() * burrow_behind_distance
		for a: float in [0.0, 40.0, -40.0, 80.0, -80.0]:
			var spot: Vector3 = nearest.global_position + behind.rotated(Vector3.UP, deg_to_rad(a))
			var ground = _find_ground(spot)
			if ground != null and _spot_is_clear(ground):
				return {"pos": ground, "look": nearest.global_position}

	var look_exit := _burrow_pick_look_exit()
	if not look_exit.is_empty():
		return look_exit

	var fwd := -global_transform.basis.z
	fwd.y = 0.0
	fwd = fwd.normalized()
	for f: float in [1.0, 0.7, 0.4]:
		var spot2: Vector3 = global_position + fwd * burrow_distance * f
		var ground2 = _find_ground(spot2)
		if ground2 != null and _spot_is_clear(ground2):
			return {"pos": ground2, "look": null}
	return {}


## Finds the terrain surface under a point (skips trees, rocks and enemies the ray passes through).
func _find_ground(p: Vector3) -> Variant:
	var space := get_world_3d().direct_space_state
	var from := Vector3(p.x, global_position.y + 60.0, p.z)
	var to := Vector3(p.x, global_position.y - 80.0, p.z)
	var exclude: Array[RID] = [get_rid()]
	var first_hit = null
	for i in 6:
		var q := PhysicsRayQueryParameters3D.create(from, to)
		q.exclude = exclude
		q.collision_mask = weapon_clip_mask
		var r := space.intersect_ray(q)
		if r.is_empty():
			break
		if first_hit == null:
			first_hit = r.position
		if _is_terrain_body(r.collider):
			return r.position
		exclude.append(r.rid)
	return first_hit


## True if this physics body belongs to the terrain (a chunk of ground_chunks.gd).
func _is_terrain_body(col: Object) -> bool:
	var n := col as Node
	for i in 4:
		if n == null:
			return false
		if n.has_method("height_at"):
			return true
		n = n.get_parent()
	return false


## True if nothing solid (other than the ground and enemies) is standing at this spot.
func _spot_is_clear(pos: Vector3) -> bool:
	var shape := SphereShape3D.new()
	shape.radius = 0.45
	var q := PhysicsShapeQueryParameters3D.new()
	q.shape = shape
	q.transform = Transform3D(Basis(), pos + Vector3.UP * 1.2)
	q.collision_mask = weapon_clip_mask
	q.exclude = [get_rid()]
	for h in get_world_3d().direct_space_state.intersect_shape(q, 8):
		var c = h.collider
		if c == null or _is_terrain_body(c) or (c is Node and (c as Node).is_in_group("enemy")):
			continue
		return false
	return true


# -------------------------
# PLAYER SHADOW
# -------------------------

## An invisible capsule that only casts shadows (you never see it, but the sun and moon do).
func _build_player_shadow() -> void:
	var shape := collision.shape as CapsuleShape3D
	if shape == null:
		return
	var cap := CapsuleMesh.new()
	cap.radius = shape.radius
	cap.height = shape.height
	shadow_mesh = MeshInstance3D.new()
	shadow_mesh.mesh = cap
	shadow_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
	add_child(shadow_mesh)


func _update_player_shadow() -> void:
	if shadow_mesh == null:
		return
	var shape := collision.shape as CapsuleShape3D
	shadow_mesh.visible = player_shadow_enabled and not is_dead
	var cap := shadow_mesh.mesh as CapsuleMesh
	if not is_equal_approx(cap.height, shape.height):
		cap.height = shape.height
	# Keep the feet on the ground while the capsule shrinks for crouching and rolling.
	var feet_y := collision.position.y - stand_height * 0.5
	shadow_mesh.position = Vector3(collision.position.x, feet_y + shape.height * 0.5, collision.position.z)


# -------------------------
# WEAPON CLIP GUARD
# -------------------------

## Gives every mesh on the gun its own copy of its material with depth testing off, so it always draws over
## the world. (Copies, so shared or imported materials aren't changed for anything else.)
func _make_weapon_draw_on_top() -> void:
	var skipped := 0
	for node in Weapon.find_children("*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		if mi == null or mi.mesh == null:
			continue
		for i in mi.mesh.get_surface_count():
			var mat := mi.get_active_material(i)
			if mat is BaseMaterial3D:
				var copy := mat.duplicate() as BaseMaterial3D
				copy.no_depth_test = true
				copy.render_priority = weapon_render_priority
				mi.set_surface_override_material(i, copy)
			elif mat != null:
				skipped += 1
	if skipped > 0:
		push_warning("Weapon draw-on-top: %d material(s) aren't StandardMaterial3D/ORMMaterial3D (probably shaders), so they were left alone." % skipped)


## Strips last frame's clip offset, so weapon.gd always sees (and lerps from) its own clean position.
func _remove_weapon_clip() -> void:
	if Weapon and is_instance_valid(Weapon):
		if _weapon_clip_pos != Vector3.ZERO or _weapon_clip_rot != 0.0:
			Weapon.position -= _weapon_clip_pos
			Weapon.rotation.x -= _weapon_clip_rot
	_weapon_clip_pos = Vector3.ZERO
	_weapon_clip_rot = 0.0


var _weapon_clip_timer := 0.0
var _weapon_clip_target := 0.0


func _update_weapon_clip(delta: float) -> void:
	var w := Weapon as Node3D
	if w == null or not is_instance_valid(w) or camera == null:
		return

	# PERFORMANCE: the two wall-check rays are only re-cast about 20 times a second; the smoothing below hides the gaps.
	_weapon_clip_timer -= delta
	if _weapon_clip_timer <= 0.0:
		_weapon_clip_timer = 0.05
		_weapon_clip_target = 0.0
		if weapon_clip_enabled and not is_dead and not is_burrowing:
			_weapon_clip_target = _weapon_clip_needed(w)
	var target := _weapon_clip_target

	var rate := weapon_clip_out_speed if target > _weapon_clip_amount else weapon_clip_return_speed
	_weapon_clip_amount = lerpf(_weapon_clip_amount, target, 1.0 - exp(-rate * delta))
	if _weapon_clip_amount < 0.0005:
		_weapon_clip_amount = 0.0
		return

	# The weapon is a child of the camera, so +Z is "back toward your face".
	var frac := _weapon_clip_amount / maxf(weapon_clip_max_pullback, 0.001)
	_weapon_clip_pos = Vector3(0.0, _weapon_clip_amount * weapon_clip_lift, _weapon_clip_amount)
	_weapon_clip_rot = deg_to_rad(weapon_clip_pitch_up_degrees) * frac
	w.position += _weapon_clip_pos
	w.rotation.x += _weapon_clip_rot


## How far (metres) the muzzle currently sits inside solid geometry, found with rays from the camera and from the
## gun's own origin out to the muzzle (plus a small margin). 0 = clear.
func _weapon_clip_needed(w: Node3D) -> float:
	var muzzle_node := w.get_node_or_null("muzzlePoint") as Node3D
	var tip: Vector3
	if muzzle_node:
		tip = muzzle_node.global_position
	else:
		tip = w.global_position + (-w.global_transform.basis.z).normalized() * 0.8

	var space := get_world_3d().direct_space_state
	var starts: Array[Vector3] = [camera.global_position, w.global_position]
	var worst := 0.0
	for start in starts:
		var seg: Vector3 = tip - start
		var seg_len := seg.length()
		if seg_len < 0.01:
			continue
		var end: Vector3 = tip + seg / seg_len * weapon_clip_margin
		var q := PhysicsRayQueryParameters3D.create(start, end)
		q.exclude = [get_rid()]
		q.collision_mask = weapon_clip_mask
		var hit := space.intersect_ray(q)
		if not hit.is_empty():
			worst = maxf(worst, end.distance_to(hit.position))
	return clampf(worst, 0.0, weapon_clip_max_pullback)


# -------------------------
# HEALTH / SHIELD
# -------------------------

## Matches the signature bullet.gd already calls on enemies:
## body.take_damage(dmg, hit_point, shooter) — so bullet.gd needs NO changes
## to also damage the player. Shield absorbs first, then health.
func take_damage(amount: float, hit_point: Vector3 = Vector3.ZERO, shooter: Node = null) -> void:
	if is_dead or amount <= 0.0 or invuln_timer > 0.0:
		return

	var remaining := amount
	var had_shield := shield > 0.0

	if shield > 0.0:
		var absorbed: float = min(shield, remaining)
		shield -= absorbed
		remaining -= absorbed

	if remaining > 0.0:
		health = max(health - remaining, 0.0)

	shield_regen_timer = shield_regen_delay
	health_regen_timer = health_regen_delay
	invuln_timer = invuln_time

	_flash_damage(amount - remaining, remaining)   # (damage the shield took, damage health took)

	# A hit that fully breaks the shield makes it take longer to come back.
	if had_shield and shield <= 0.0:
		shield_regen_timer = shield_regen_delay + shield_break_extra_delay
		shield_broken.emit()

	stats_changed.emit()

	if health <= 0.0 and not is_dead:
		die()


## Builds the maroon vignette overlay in code, so no scene changes are needed.
func _build_damage_flash() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 50
	add_child(layer)

	var shader := Shader.new()
	shader.code = """
shader_type canvas_item;
uniform vec4 health_color : source_color = vec4(0.85, 0.05, 0.05, 1.0);
uniform vec4 shield_color : source_color = vec4(0.1, 0.4, 1.0, 1.0);
uniform vec4 both_color : source_color = vec4(0.6, 0.1, 0.9, 1.0);
uniform float health_intensity = 0.0;
uniform float shield_intensity = 0.0;
uniform float both_intensity = 0.0;
uniform float inner_radius = 0.3;
void fragment() {
	float d = length(UV - vec2(0.5)) * 1.4142;
	float v = smoothstep(inner_radius, 1.0, d);
	float total = health_intensity + shield_intensity + both_intensity;
	vec3 col = (health_color.rgb * health_intensity + shield_color.rgb * shield_intensity + both_color.rgb * both_intensity) / max(total, 0.0001);
	float peak = max(max(health_intensity, shield_intensity), both_intensity);
	COLOR = vec4(col, clamp(v * peak, 0.0, 1.0));
}
"""
	var mat := ShaderMaterial.new()
	mat.shader = shader
	mat.set_shader_parameter("health_color", health_flash_color)
	mat.set_shader_parameter("shield_color", shield_flash_color)
	mat.set_shader_parameter("both_color", both_flash_color)
	mat.set_shader_parameter("inner_radius", damage_flash_inner)
	mat.set_shader_parameter("health_intensity", 0.0)
	mat.set_shader_parameter("shield_intensity", 0.0)
	mat.set_shader_parameter("both_intensity", 0.0)

	damage_flash_rect = ColorRect.new()
	damage_flash_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	damage_flash_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	damage_flash_rect.material = mat
	layer.add_child(damage_flash_rect)


## NEW: a black shadow that creeps in from the screen edges until the whole view is dark (used while burrowing).
func _build_shadow_cover() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 60            # above the damage flash
	add_child(layer)

	var shader := Shader.new()
	shader.code = """
shader_type canvas_item;
uniform float cover = 0.0;
void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float d = length(p) / 1.4142;
	// ragged, slowly-moving edge so it feels like a shadow flowing over you, not a clean circle
	float n = sin(p.x * 5.0 + TIME * 3.0) * 0.05 + sin(p.y * 7.0 - TIME * 2.3) * 0.05 + sin((p.x + p.y) * 9.0 + TIME * 4.0) * 0.03;
	float edge = 1.5 - cover * 2.0;
	float a = smoothstep(edge - 0.3, edge + 0.3, d + n);
	if (cover > 0.995) { a = 1.0; }
	float rim = a * (1.0 - a) * 4.0;
	vec3 col = vec3(0.3, 0.06, 0.6) * rim * 0.5;   // faint purple glow on the leading edge, pure black once it has closed
	COLOR = vec4(col, a);
}
"""
	var mat := ShaderMaterial.new()
	mat.shader = shader
	mat.set_shader_parameter("cover", 0.0)

	shadow_cover_rect = ColorRect.new()
	shadow_cover_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	shadow_cover_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	shadow_cover_rect.material = mat
	shadow_cover_rect.visible = false
	layer.add_child(shadow_cover_rect)


## How dark the screen should be from where the camera is relative to the ground surface:
## fully black while the eyes are anywhere near or under the ground (so you never see the void beneath the terrain),
## fully clear once they're 0.8 m above it.
func _eye_cover(ground_y: float, clear_height: float = 1.3, black_height: float = 0.6) -> float:
	var eye_above := camera.global_position.y - ground_y
	return 1.0 - smoothstep(black_height, clear_height, eye_above)


## 0 = clear, 1 = completely black. This only sets the goal; _update_shadow_cover eases the screen toward it.
func _set_shadow_cover(v: float, instant: bool = false) -> void:
	shadow_cover_target = clampf(v, 0.0, 1.0)
	if instant:
		shadow_cover_cur = shadow_cover_target
		_apply_shadow_cover()


func _update_shadow_cover(delta: float) -> void:
	if shadow_cover_cur == shadow_cover_target:
		return
	# Closing follows your eyes with no lag, so the void under the ground can never show; opening is eased.
	var rate := 80.0 if shadow_cover_target > shadow_cover_cur else 45.0   # closes right away (never lets the void show), opens smoothly
	shadow_cover_cur = lerpf(shadow_cover_cur, shadow_cover_target, 1.0 - exp(-rate * delta))
	if absf(shadow_cover_cur - shadow_cover_target) < 0.002:
		shadow_cover_cur = shadow_cover_target
	_apply_shadow_cover()


func _apply_shadow_cover() -> void:
	if shadow_cover_rect == null:
		return
	shadow_cover_rect.visible = shadow_cover_cur > 0.001
	(shadow_cover_rect.material as ShaderMaterial).set_shader_parameter("cover", shadow_cover_cur)
	_set_void_black(shadow_cover_cur > 0.85)


## While the screen is nearly black the camera uses a plain black environment instead of the sky, so if any of the
## empty space under the ground gets drawn, it is black and not the bright sky / white void.
func _set_void_black(on: bool) -> void:
	if camera == null:
		return
	if on:
		if camera.environment != _void_env or _void_env == null:
			if _void_env == null:
				_void_env = Environment.new()
				_void_env.background_mode = Environment.BG_COLOR
				_void_env.background_color = Color.BLACK
				_void_env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
				_void_env.ambient_light_color = Color.BLACK
			_saved_cam_env = camera.environment
			camera.environment = _void_env
	elif _void_env != null and camera.environment == _void_env:
		camera.environment = _saved_cam_env


## Kick the flash: blue if only the shield took damage, red if only health did, purple if one hit
## hurt both. Bigger hits flash harder.
func _flash_damage(shield_dmg: float, health_dmg: float) -> void:
	if shield_dmg > 0.0 and health_dmg > 0.0:
		var total := shield_dmg + health_dmg
		var bs := lerpf(damage_flash_min, damage_flash_max, clampf(total / ((max_health + max_shield) * 0.3), 0.0, 1.0))
		both_flash = maxf(both_flash, bs)
		return
	if shield_dmg > 0.0:
		var ss := lerpf(damage_flash_min, damage_flash_max, clampf(shield_dmg / (max_shield * 0.4), 0.0, 1.0))
		shield_flash = maxf(shield_flash, ss)
	if health_dmg > 0.0:
		var hs := lerpf(damage_flash_min, damage_flash_max, clampf(health_dmg / (max_health * 0.4), 0.0, 1.0))
		health_flash = maxf(health_flash, hs)


## Call for healing pickups — only restores health, not shield.
func heal(amount: float) -> void:
	if amount <= 0.0:
		return
	health = min(health + amount, max_health)
	stats_changed.emit()


## Call for shield pickups — instant restore, separate from passive regen.
func add_shield(amount: float) -> void:
	if amount <= 0.0:
		return
	shield = min(shield + amount, max_shield)
	stats_changed.emit()


## Called by enemies when they land a hit. Shoves the player and briefly
## reduces air/ground control so the hit actually feels like something.
func apply_knockback(impulse: Vector3) -> void:
	velocity += impulse
	knockback_timer = 0.25
	is_sliding = false
	is_wall_clinging = false


## Kill the player and schedule a respawn. `wait` < 0 uses respawn_delay.
func die(wait: float = -1.0) -> void:
	if is_dead:
		return
	is_dead = true
	health = 0.0

	is_sliding = false
	is_dashing = false
	is_rolling = false
	roll_is_air = false
	is_knocked_down = false
	is_burrowing = false   # NEW
	stealth_timer = 0.0
	_end_shadow_travel()
	_set_weapon_visible(true)
	_restore_camera_near()
	burrow_cam_lift = 0.0
	_set_shadow_cover(0.0, true)
	roll_request_pending = false
	is_slamming = false
	is_wall_clinging = false
	is_crouching = false
	is_sprinting = false
	is_zooming = false

	stats_changed.emit()
	died.emit()

	var t := respawn_delay if wait < 0.0 else wait
	await get_tree().create_timer(t).timeout
	respawn()


func respawn() -> void:
	global_position = spawn_position
	rotation = Vector3(0.0, spawn_yaw, 0.0)
	pitch = 0.0
	head.rotation.x = 0.0
	velocity = Vector3.ZERO

	health = max_health
	shield = max_shield
	stamina = max_stamina
	dash_cooldown_timer = 0.0
	burrow_cooldown_timer = 0.0   # NEW
	is_burrowing = false          # NEW
	stealth_timer = 0.0
	_set_weapon_visible(true)
	_restore_camera_near()
	burrow_cam_lift = 0.0
	_set_shadow_cover(0.0, true)
	stamina_regen_timer = 0.0
	shield_regen_timer = 0.0
	health_regen_timer = 0.0
	knockback_timer = 0.0
	knockdown_timer = 0.0
	is_knocked_down = false
	roll_is_air = false
	was_wall_contact = false
	wall_hit_cooldown_timer = 0.0
	health_flash = 0.0
	shield_flash = 0.0
	both_flash = 0.0
	restore_camera_pitch = false
	sprint_ramp = 0.0
	was_on_floor = false

	# Undo the death-cam and crouch squash.
	camera.rotation = Vector3(base_camera_rot_x, 0.0, 0.0)
	camera.position = base_camera_pos
	_roll_cam_offset = Vector3.ZERO
	var shape = collision.shape as CapsuleShape3D
	if shape:
		shape.height = stand_height

	is_dead = false
	invuln_timer = respawn_invuln_time
	stats_changed.emit()
	respawned.emit()


## While dead: no input, body settles to the ground, camera slumps over.
func _dead_physics(delta: float) -> void:
	velocity.x = move_toward(velocity.x, 0.0, 20.0 * delta)
	velocity.z = move_toward(velocity.z, 0.0, 20.0 * delta)
	if not is_on_floor():
		velocity += get_gravity() * delta
	move_and_slide()

	camera.rotation.z = lerp(camera.rotation.z, deg_to_rad(65.0), 3.0 * delta)
	camera.position.y = lerp(camera.position.y, crouch_cam_y - 0.4, 3.0 * delta)


func update_health_and_shield(delta: float) -> void:
	if is_dead:
		return

	invuln_timer = max(invuln_timer - delta, 0.0)

	var changed := false

	# Shield regenerates on its own delay/rate once out of combat.
	shield_regen_timer = max(shield_regen_timer - delta, 0.0)
	if shield_regen_timer <= 0.0 and shield < max_shield:
		shield = min(shield + shield_regen_rate * delta, max_shield)
		changed = true

	# Health only regens if health_regen_rate > 0 (off by default).
	health_regen_timer = max(health_regen_timer - delta, 0.0)
	if health_regen_rate > 0.0 and health_regen_timer <= 0.0 and health < max_health:
		health = min(health + health_regen_rate * delta, max_health)
		changed = true

	if changed:
		stats_changed.emit()


# -------------------------
# DASH / ROLL
# -------------------------

## One-time stamina chunk for a jump. Never blocks the jump — it just bottoms out at 0.
func _spend_jump_stamina() -> void:
	if jump_stamina_cost <= 0.0:
		return
	stamina = max(stamina - jump_stamina_cost, 0.0)
	stamina_regen_timer = stamina_regen_delay
	stats_changed.emit()


## How many full dashes your current stamina can pay for (handy for a HUD readout).
func get_dash_charges() -> int:
	return int(stamina / dash_stamina_cost + 0.0001)


func start_dash(force_roll := false, tap_dir := Vector2.ZERO):
	# Dashing while crouched, sliding, or in mid-air turns the dash into a roll.
	# A double-tapped movement key (force_roll) is always a roll, even standing on the ground.
	var rolling := force_roll or is_crouching or is_sliding or not is_on_floor()

	# Leaving a slide into a roll keeps you low; a normal dash out of a slide is not possible anymore.
	if is_sliding:
		is_sliding = false

	is_slamming = false
	is_wall_clinging = false
	is_sprinting = false

	is_rolling = rolling
	roll_is_air = rolling and not is_on_floor()   # air rolls get the gentler camera + the "must finish it" rule
	# Only count an early landing as a botched roll if the hop had enough airtime to finish it.
	# An air dash goes out level: cancel the fall/rise at the start so you don't glide diagonally into the ground.
	if roll_is_air and air_roll_hold_height:
		velocity.y = 0.0
	roll_can_botch = roll_is_air and _air_time_estimate() >= roll_duration * air_roll_complete_progress
	roll_progress = 0.0
	# Never roll slower than the speed you were already carrying (keeps momentum).
	roll_current_speed = maxf(air_roll_min_speed if roll_is_air else roll_speed, Vector2(velocity.x, velocity.z).length())

	is_dashing = true
	dash_timer = roll_duration if rolling else dash_duration
	dash_cooldown_timer = dash_cooldown

	# Dashing/rolling costs stamina and pauses stamina regen briefly.
	stamina = max(stamina - dash_stamina_cost, 0.0)
	stamina_regen_timer = stamina_regen_delay
	stats_changed.emit()

	if rolling:
		if roll_grants_iframes:
			invuln_timer = max(invuln_timer, roll_iframe_time)
	elif dash_grants_iframes:
		invuln_timer = max(invuln_timer, dash_duration + 0.05)

	var input_dir := Input.get_vector("move_left","move_right","move_forward","move_back")
	# Roll direction comes from the movement keys, not from where the mouse is looking.
	# (If the tapped key was already released, fall back to the direction that was tapped.)
	if input_dir.length() < 0.1 and tap_dir != Vector2.ZERO:
		input_dir = tap_dir
	var dir := (transform.basis * Vector3(input_dir.x, 0, input_dir.y)).normalized()

	if dir.length() == 0:
		dir = -transform.basis.z

	dash_direction = dir.normalized()


## Rough time (seconds) until you land, using the same gravity an air roll uses (rise, then the heavier fall).
func _air_time_estimate() -> float:
	var shape := collision.shape as CapsuleShape3D
	if shape == null:
		return 99.0
	var feet_y := global_position.y + collision.position.y - shape.height * 0.5
	var from := Vector3(global_position.x, feet_y + 0.1, global_position.z)
	var q := PhysicsRayQueryParameters3D.create(from, from + Vector3.DOWN * 60.0)
	q.exclude = [get_rid()]
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	if hit.is_empty():
		return 99.0
	var d := maxf(feet_y - hit.position.y, 0.0)
	var g := maxf(get_gravity().length(), 0.01) * air_roll_gravity_mult
	var gf := g * fall_gravity_mult
	var vy := velocity.y
	var t := 0.0
	var h := d
	if vy > 0.0:
		t = vy / g
		h += vy * vy / (2.0 * g)
		vy = 0.0
	var down := -vy
	return t + (-down + sqrt(down * down + 2.0 * gf * h)) / gf


func _end_dash() -> void:
	is_dashing = false

	# Keep some momentum instead of stopping dead — lets you chain a dash/roll into a jump or slide.
	var exit_speed := _roll_speed_at(roll_progress) if is_rolling else dash_speed * dash_exit_momentum
	var exit_vel := dash_direction * exit_speed
	if is_rolling:
		exit_vel.y = velocity.y   # don't freeze vertical motion when an air roll ends
	velocity = exit_vel

	if is_rolling:
		is_rolling = false
		roll_is_air = false
		roll_progress = 0.0
		# Snap the camera back to neutral.
		camera.rotation.x = base_camera_rot_x
		camera.rotation.z = 0.0


## 0 -> 1 -> 0 bump over a roll (p = 0..1). Rises quickly (peak about 30% in) and eases back to 0 at the end.
func _roll_surge(p: float) -> float:
	return sin(PI * pow(clampf(p, 0.0, 1.0), 0.6))


## Speed of the current roll at progress p (0..1).
## Air roll: entry speed -> small surge -> back to the entry speed (so nothing snaps when it ends).
## Ground roll: surge at the start, then settles to roll_exit_momentum of its speed.
func _roll_speed_at(p: float) -> float:
	var surge := _roll_surge(p)
	if roll_is_air:
		return roll_current_speed * (1.0 + air_roll_speed_boost * surge)
	var settle := lerpf(1.0, roll_exit_momentum, smoothstep(0.0, 1.0, p))
	return roll_current_speed * settle * (1.0 + ground_roll_surge * surge)


## A roll that runs head-on into a wall kicks you off it, like a wall jump.
## Returns true if the bounce happened.
func _try_roll_wall_bounce() -> bool:
	var n := get_wall_normal()
	n.y = 0.0
	if n.length() < 0.1:
		return false
	n = n.normalized()

	# Only bounce if the roll is actually heading into the wall (not just grazing along it).
	if dash_direction.dot(n) > -roll_wall_bounce_min_dot:
		return false

	# Kick away from the wall: reflect the roll direction, blended with the wall normal so it never skims along it.
	var out := (dash_direction.bounce(n) + n).normalized()
	var h_speed := maxf(roll_current_speed * roll_wall_bounce_speed_mult, 6.0)

	# End the roll without the usual exit-momentum rewrite.
	is_dashing = false
	is_rolling = false
	roll_is_air = false
	roll_progress = 0.0
	is_wall_clinging = false
	restore_camera_pitch = true   # camera eases back to level instead of snapping

	velocity.x = out.x * h_speed
	velocity.z = out.z * h_speed
	# Same up-boost formula as your normal wall jump, scaled down a bit.
	velocity.y = clampf(
		h_speed * 0.22 * wall_jump_up_boost,
		min_wall_jump_up * wall_jump_up_boost,
		max_wall_jump_up * wall_jump_up_boost
	) * roll_wall_bounce_up_mult

	# Reward the wall-kick so you can chain it into another dash.
	stamina = minf(stamina + roll_wall_bounce_stamina_refund, max_stamina)
	stamina_regen_timer = stamina_regen_delay
	dash_cooldown_timer = 0.0
	stats_changed.emit()
	roll_wall_bounced.emit()
	return true


# -------------------------
# KNOCKDOWN (failed air roll)
# -------------------------
func _start_knockdown() -> void:
	# Tilt the camera toward the side you were rolling.
	var local_dir := global_transform.basis.inverse() * dash_direction
	knockdown_tilt_sign = -1.0 if local_dir.x < 0.0 else 1.0

	is_dashing = false
	is_rolling = false
	roll_is_air = false
	roll_progress = 0.0

	is_knocked_down = true
	knockdown_timer = knockdown_duration

	is_sprinting = false
	is_crouching = false
	is_sliding = false
	is_slamming = false
	is_wall_clinging = false
	sprint_ramp = 0.0

	# Skid for a moment instead of stopping dead.
	velocity.x *= 0.6
	velocity.z *= 0.6
	velocity.y = 0.0
	dash_cooldown_timer = knockdown_duration
	knocked_down.emit()


func _knockdown_physics(delta: float) -> void:
	knockdown_timer -= delta

	velocity.x = move_toward(velocity.x, 0.0, knockdown_friction * delta)
	velocity.z = move_toward(velocity.z, 0.0, knockdown_friction * delta)
	if not is_on_floor():
		velocity += get_gravity() * delta

	was_on_floor = is_on_floor()
	move_and_slide()

	if global_position.y < kill_height:
		die(void_respawn_delay)
		return

	if knockdown_timer <= 0.0:
		# Back on your feet — unless there's a low ceiling, then stay crouched.
		is_knocked_down = false
		is_crouching = not can_stand_up()
		restore_camera_pitch = true

	handle_crouch(delta)
	update_fov(delta)
	update_camera_tilt(delta)
	apply_headbob(delta)


# -------------------------
# GROUND SLAM
# -------------------------
func start_slam() -> void:
	is_slamming = true
	is_wall_clinging = false
	is_sprinting = false
	velocity.x *= 0.3
	velocity.z *= 0.3
	velocity.y = -slam_speed


func _slam_impact() -> void:
	is_slamming = false
	var hit_pos := global_position

	for e in get_tree().get_nodes_in_group("enemy"):
		if e == self or not e.has_method("take_damage"):
			continue
		var d: float = e.global_position.distance_to(hit_pos)
		if d <= slam_radius:
			var falloff := 1.0 - clampf(d / slam_radius, 0.0, 1.0) * 0.5
			e.take_damage(slam_damage * falloff, e.global_position, self)

	# Hold jump as you land for a big bounce.
	if Input.is_action_pressed("jump"):
		velocity.y = slam_bounce_velocity


# -------------------------
# SLIDE
# -------------------------
func start_slide():
	is_sliding = true
	slide_timer = slide_duration
	slide_speed = slide_base_speed * slide_burst

	var flat := Vector3(velocity.x, 0.0, velocity.z)
	if flat.length() > 0.1:
		slide_direction = flat.normalized()
	else:
		slide_direction = -transform.basis.z

	slide_air_time = 0.0
	velocity.x = slide_direction.x * slide_speed
	velocity.z = slide_direction.z * slide_speed
	is_crouching = true


func stop_slide():
	is_sliding = false

	if can_stand_up():
		is_crouching = false
		# Only go back to sprinting if there's stamina for it (so a slide that ends while you're gassed
		# doesn't put you straight back into a sprint that would be cut off again).
		is_sprinting = stamina > min_stamina_to_sprint


## The horizontal normal of a steep wall the body bumped into on its last move (zero if none). Floors, ceilings and enemies don't count.
func _find_cling_wall() -> Vector3:
	for i in get_slide_collision_count():
		var c := get_slide_collision(i)
		var n := c.get_normal()
		if n.y > cos(deg_to_rad(wall_cling_min_angle)) or n.y < cos(deg_to_rad(wall_cling_max_angle)) - 0.05:
			continue                                   # ground you can walk on (gentler than the cling angle), or a ceiling / overhang
		var col := c.get_collider() as Node
		if col != null and col.is_in_group("enemy"):
			continue
		n.y = 0.0
		if n.length() > 0.1:
			return n.normalized()
	if get_slide_collision_count() == 0 and is_on_wall():
		var wn := get_wall_normal()
		if wn.y > cos(deg_to_rad(wall_cling_min_angle)) or wn.y < cos(deg_to_rad(wall_cling_max_angle)) - 0.05:
			return Vector3.ZERO
		wn.y = 0.0
		if wn.length() > 0.1:
			return wn.normalized()
	return Vector3.ZERO


func can_stand_up() -> bool:
	var space_state = get_world_3d().direct_space_state

	var query = PhysicsRayQueryParameters3D.create(
		global_position,
		global_position + Vector3.UP * headspace_check_distance
	)

	query.exclude = [self]

	return space_state.intersect_ray(query).is_empty()


# -------------------------
# FOV
# -------------------------
func update_fov(delta: float) -> void:
	# While aiming, the weapon script (handle_ads) owns camera.fov directly —
	# don't fight it here.
	if is_zooming:
		return

	var target = normal_fov

	var sprint_multiplier := 1.3 if is_sprinting else 1.0

	if is_rolling:
		# FOV follows the speed surge: widens a little as you launch, then settles back.
		var surge := _roll_surge(roll_progress)
		if roll_is_air:
			target = normal_fov + air_roll_fov_kick * surge
		else:
			target = normal_fov + roll_fov_change + roll_fov_kick * surge
	elif is_dashing:
		target = dash_fov
	elif is_slamming:
		target = slam_fov
	elif is_wall_clinging:
		target = wall_cling_fov
	elif is_sliding:
		# Slide widens further than sprint, scaled by how fast the slide still is.
		var slide_amount := clampf(slide_speed / slide_base_speed, 0.0, 1.0)
		target = lerp(normal_fov, slide_fov, slide_amount)
	elif is_sprinting:
		# FOV widens in step with the sprint ramp-up, not instantly
		target = lerp(normal_fov, sprint_fov, sprint_ramp) + sprint_fov_punch * sin(PI * clampf(sprint_ramp, 0.0, 1.0))
	elif is_crouching or is_knocked_down:
		target = normal_fov - 5.0

	current_fov = lerp(current_fov, target, fov_speed * sprint_multiplier * delta)
	camera.fov = current_fov


# -------------------------
# CAMERA TILT
# -------------------------
func update_camera_tilt(delta: float) -> void:
	# Take off last frame's roll-pivot shift first, so the camera position is clean before anything else touches it.
	_clear_roll_cam_offset()

	# Roll camera.
	if is_rolling:
		var local_dir := global_transform.basis.inverse() * dash_direction

		# AIR roll = the camera stays level (no tilt, no spin). The speed surge + FOV kick carry the feel.
		if roll_is_air:
			camera.rotation.x = lerp(camera.rotation.x, base_camera_rot_x, 10.0 * delta)
			camera.rotation.z = lerp(camera.rotation.z, 0.0, 10.0 * delta)
			return

		# GROUND roll: backward = back-flip, sideways = barrel roll, forward = no camera flip,
		# or just a gentle tilt if roll_full_spin is off (the default now).
		var amount: float
		if roll_full_spin:
			# Smoothstep easing: the spin starts and ends gently instead of snapping.
			var eased := roll_progress * roll_progress * (3.0 - 2.0 * roll_progress)
			amount = deg_to_rad(roll_spin_degrees) * eased
		else:
			# Smooth dip that peaks mid-roll and returns to level by the end — no spinning.
			amount = deg_to_rad(roll_camera_tilt_degrees) * sin(roll_progress * PI)
		# No front rolls: only a backward roll pitches the camera. Forward rolls get no flip
		# (sideways rolls still barrel-roll via the z rotation below).
		# Spin around ONE axis at the full angle, so diagonals do the whole flip too.
		var spin_axis := Vector3(maxf(local_dir.z, 0.0), 0.0, -local_dir.x)
		if spin_axis.length() > 0.01:
			var axis_n := spin_axis.normalized()
			var spin := Basis(axis_n, amount)
			camera.basis = spin * Basis.from_euler(Vector3(base_camera_rot_x, 0.0, 0.0))

			# Pivot on the body's edge on the side being rolled toward. (Off by default now: roll_pivot_edge_scale = 0.)
			var shape := collision.shape as CapsuleShape3D
			if shape and roll_pivot_edge_scale > 0.0:
				var edge_dir := Vector3(local_dir.x, 0.0, maxf(local_dir.z, 0.0)).normalized()
				# The pivot sits level with the camera, out at the side of your body (true horizontal, even when looking up/down).
				var rest := camera.position
				var pivot := rest + head.transform.basis.inverse() * (edge_dir * shape.radius * roll_pivot_edge_scale + Vector3.UP * roll_pivot_height_offset)
				# Orbit the camera's resting position around the pivot by the same rotation as the camera itself.
				_roll_cam_offset = (pivot + spin * (rest - pivot)) - rest
				camera.position += _roll_cam_offset

				# Keep the camera above the ground: if the swing would dip below the clearance height (measured up
				# from your feet), lift it by the shortfall. Done in world space, then converted back to head space.
				var feet_y := global_position.y + collision.position.y - shape.height * 0.5   # the capsule's real bottom (it shrinks while rolling)
				var shortfall := (feet_y + roll_camera_min_height) - camera.global_position.y
				if shortfall > 0.0:
					var lift := head.global_transform.basis.inverse() * Vector3(0.0, shortfall, 0.0)
					_roll_cam_offset += lift
					camera.position += lift
		return

	# Knocked down — camera lists to one side and looks slightly down, easing back to level as you get up.
	if is_knocked_down:
		var k := clampf(knockdown_timer / maxf(knockdown_duration, 0.01), 0.0, 1.0)
		var target_z := deg_to_rad(knockdown_camera_tilt_degrees) * knockdown_tilt_sign * k
		var target_x := base_camera_rot_x - deg_to_rad(6.0) * k
		camera.rotation.z = lerp(camera.rotation.z, target_z, 12.0 * delta)
		camera.rotation.x = lerp(camera.rotation.x, target_x, 12.0 * delta)
		return

	var target_roll := rad_to_deg(_bob_roll)    # footstep roll while running (zero otherwise)

	if is_wall_clinging:
		target_roll = -wall_cling_normal.x * 12.0
	elif is_sliding:
		target_roll = slide_tilt_amount * slide_direction.x

	camera.rotation.z = lerp(camera.rotation.z, deg_to_rad(target_roll), 6.0 * delta)

	# After a wall bounce / getting up, ease the camera pitch back to neutral (only then, so this
	# never fights anything else that touches camera.rotation.x, like recoil).
	if restore_camera_pitch:
		camera.rotation.x = lerp(camera.rotation.x, base_camera_rot_x, 8.0 * delta)
		if absf(camera.rotation.x - base_camera_rot_x) < 0.002:
			camera.rotation.x = base_camera_rot_x
			restore_camera_pitch = false

	var pos := camera.position
	pos.x = lerp(pos.x, slide_direction.x * slide_lean_amount, 6.0 * delta)
	camera.position = pos


# -------------------------
# CROUCH
# -------------------------
## Removes the camera shift that the roll pivot added last frame (a no-op when there isn't one).
func _clear_roll_cam_offset() -> void:
	if _roll_cam_offset != Vector3.ZERO:
		camera.position -= _roll_cam_offset
		_roll_cam_offset = Vector3.ZERO


func handle_crouch(delta: float) -> void:
	_clear_roll_cam_offset()   # so the crouch height lerp works on the real camera position, not the pivot-shifted one

	var shape = collision.shape as CapsuleShape3D
	if not shape:
		return

	# Rolling (including in the air) and being knocked down both tuck you down to crouch size.
	var low := is_crouching or is_rolling or is_knocked_down
	var target_h = crouch_height if low else stand_height
	var target_y = crouch_cam_y if low else stand_cam_y
	if is_knocked_down:
		target_y = crouch_cam_y - knockdown_camera_drop   # lower still; rises as you get up

	shape.height = lerp(shape.height, target_h, crouch_lerp_speed * delta)
	camera.position.y = lerp(camera.position.y, target_y, crouch_lerp_speed * delta)


# -------------------------
# HEAD BOB
# -------------------------
func apply_headbob(delta: float) -> void:
	if is_rolling or is_knocked_down or is_burrowing:
		_bob_roll = 0.0
		return  # no bobbing on top of the roll tilt / knockdown drop

	var hs := Vector2(velocity.x, velocity.z).length()
	var moving := is_on_floor() and not in_water and hs > 0.5 and not is_sliding and not is_wall_clinging

	var want_sprint := 1.0 if (moving and is_sprinting and not is_crouching and hs > speed * 0.8) else 0.0
	_bob_sprint_k = lerpf(_bob_sprint_k, want_sprint, 1.0 - exp(-7.0 * delta))
	var ks := _bob_sprint_k

	if not moving:
		# Standing still (or in the air / sliding): ease everything back to rest.
		_bob_roll = lerpf(_bob_roll, 0.0, 1.0 - exp(-10.0 * delta))
		if not restore_camera_pitch:
			camera.rotation.x = lerpf(camera.rotation.x, base_camera_rot_x, 1.0 - exp(-10.0 * delta))
		if not is_sliding:
			camera.position = camera.position.lerp(base_camera_pos, 10.0 * delta)
		return

	# Footsteps are tied to distance covered, so the rhythm matches how fast you really move.
	var stride := lerpf(walk_stride_length, sprint_stride_length, ks)
	_step_phase = fposmod(_step_phase + hs * delta / stride * PI, TAU)
	var u := fposmod(_step_phase, PI) / PI                 # 0 at the instant a foot lands, then 0..1 until the next one
	var dip := 1.0 - smoothstep(0.0, 0.6, u)              # sharp at the footfall, easing out
	var side := sin(_step_phase)                          # one full left-right sway every two steps

	var amt := lerpf(crouch_bob_amount if is_crouching else walk_bob_amount, sprint_bob_amount, ks)
	var sway := lerpf(walk_bob_sway, sprint_bob_sway, ks)
	var speed_k := clampf(hs / maxf(speed, 0.1), 0.0, 1.0)  # a slow shuffle barely moves the camera at all

	var offset := Vector3(
		side * sway * speed_k,
		-dip * amt * speed_k - sprint_cam_drop * ks * sprint_ramp,
		0.0
	)
	var follow := lerpf(12.0, 22.0, ks)                    # snappier footfalls while sprinting
	camera.position = camera.position.lerp(base_camera_pos + offset, follow * delta)

	# The view nods and rolls with each step and tips forward while you run.
	_bob_roll = deg_to_rad(sprint_bob_roll_degrees) * side * ks * sprint_ramp
	if not restore_camera_pitch:
		var pitch := -deg_to_rad(sprint_bob_pitch_degrees) * dip * ks - deg_to_rad(sprint_cam_lean_degrees) * ks * sprint_ramp
		camera.rotation.x = lerpf(camera.rotation.x, base_camera_rot_x + pitch, 1.0 - exp(-follow * delta))
