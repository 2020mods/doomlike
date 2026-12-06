--!strict

--[=[
	Movement configuration.

	Everything below is DERIVED, not eyeballed. Each block names the original
	DOOM constant and shows the arithmetic, so the resulting Roblox number can be
	re-checked against `linuxdoom-1.10` instead of trusted.

	Ground movement — classic DOOM (P_MovePlayer / P_XYMovement)
	-------------------------------------------------------------
	  thrust per tic  = forwardmove[1] * 2048 / 65536
	                  = 50 * 2048 / 65536 = 1.5625 map units/tick of velocity
	  friction        = x * 0xE800 / 0x10000 = x * 0.90625 per tic
	  terminal speed  = thrust / (1 - friction) = 1.5625 / 0.09375 = 16.6667 mu/tic
	                  = 583.33 mu/s = 48.61 studs/s at 12 map units per stud.
	  walking         = forwardmove[0] = 25 -> 8.3333 mu/tic = 291.67 mu/s = 24.31 studs/s
	  strafing        = sidemove[] = 40 / 24 -> ratios 0.8 (run) and 0.96 (walk)
	  straferun      = sqrt(16.6667^2 + 13.3333^2) = 21.34 mu/tic (SR40, +28%)
	                  = 62.24 studs/s; MAXPLMOVE clamps each axis to 50 input units.

	Air movement — Quake PM_AirAccelerate, scaled (see ScaleConfig)
	---------------------------------------------------------------
	  Quake's 320 u/s wish speed is mapped onto our 48.61 studs/s run speed, so
	  `AirAccelerate` keeps Quake's dimensionless value of 10 and the 30 u/s
	  addspeed cap becomes 30/320 = 9.375% of run speed (4.56 studs/s).
	  The formula is reproduced exactly in DoomMovementMath.stepAirAccelerate.

	Jumps — custom adaptation, clearly labelled (spec 3.1 item 5)
	------------------------------------------------------------
	  Classic DOOM has no jump. Roblox gravity is 196.2 studs/s^2, so a 34-stud
	  apex needs sqrt(2 * 196.2 * 34) = 115.5 studs/s of launch velocity.
	  DOOM's own vertical launch constant (PTR_ShootSpecial / A_* upward momz)
	  is 8 map units/tick = 8 * 35 / 12 = 23.33 studs/s, i.e. far too low to be
	  fun in Roblox, which is exactly why jumping is flagged as an adaptation
	  rather than an original value.

	Everything is in Roblox studs and studs/second at the point of use.
]=]

--[=[
	Scale constants are mirrored here as plain numbers so this module stays free
	of Roblox APIs and can be unit-tested offline (and so every derived speed is
	visible as arithmetic rather than hidden behind a require). The mirroring is
	guarded by the `MovementConfig` test suite, which asserts these values still
	agree with `ScaleConfig`.
]=]
local TICRATE = 35
-- Midpoint of the two source specifications (12 and 14.4 u/stud); see
-- ScaleConfig for the derivation. A plain number here keeps this module free of
-- Roblox APIs for offline tests; the MovementConfig suite asserts the mirror
-- still agrees with ScaleConfig.
local MU = 13.2
-- Shared gravity, 800 units/s^2, converted once here. Validated against
-- ScaleConfig.Derived.GravityStudsPerSecondSquared by the tests.
local GRAVITY_STUDS = 800 / MU

export type DiagonalMode = "ClassicAdditive" | "Normalized"

export type MovementConfigType = {
	ReferenceTickRate: number,
	AlwaysRunDefault: boolean,
	WalkToggleEnabled: boolean,

	-- Target horizontal speeds (studs/s).
	RunForwardSpeed: number,
	RunBackwardSpeed: number,
	RunStrafeSpeed: number,
	WalkForwardSpeed: number,
	WalkBackwardSpeed: number,
	WalkStrafeSpeed: number,

	-- DOOM input units, kept so the derivation stays visible in code.
	RunForwardMove: number,
	RunStrafeMove: number,
	WalkForwardMove: number,
	WalkStrafeMove: number,
	MaxPlayerMove: number,

	DiagonalMode: DiagonalMode,
	MaxRunDiagonalSpeed: number,
	MaxWalkDiagonalSpeed: number,

	-- Ground friction expressed exactly as DOOM does: a per-tic multiplier.
	GroundFrictionPerTick: number,
	StopSpeedThreshold: number,

	-- Quake air parameters (already converted to studs).
	AirAccelerate: number,
	AirAddSpeedCap: number,
	AirWishSpeedCap: number,
	MaxAirSpeed: number,
	AirFrictionPerTick: number,
	QuakeWishSpeedStuds: number,

	-- Fixed simulation step (spec 3.4).
	FixedStepHz: number,
	MaxStepsPerFrame: number,
	MaxAccumulatedSeconds: number,

	-- Jumping / bunny hopping (custom adaptation).
	JumpEnabled: boolean,
	AutoBhopEnabled: boolean,
	JumpVelocity: number,
	CoyoteTime: number,
	JumpBufferTime: number,
	CrouchEnabled: boolean,
	Gravity: number,

	-- ONE-PART BODY. The player is a single rectangular part (like a Quake/
	-- GoldSrc player hull), not a six-limbed R6 rig. This removes an entire class
	-- of bugs: there are no legs to catch on step edges and no limbs to wedge in
	-- corners, so the movement code is the only thing that decides collisions.
	BodyWidth: number,
	BodyHeight: number,
	BodyDepth: number,
	-- Chassis mode: when true the R6 rig is replaced by a one-part body at spawn.
	SinglePartBody: boolean,
	-- Distance from the body centre down to the soles. For a one-part body this
	-- is simply half the body height.
	FeetOffset: number,
	-- Vertical space needed to STAND on a surface: soles -> top of the body.
	-- With a one-part body this is simply BodyHeight; kept as a separate name so
	-- call sites express intent (clearance vs stature) and cannot regress into
	-- the old "ray from the root passes through the head" bug.
	ClearanceHeight: number,
	StandingHeight: number,
	-- Vertical resolution of the step-up height scan (studs of lift per sample)
	-- and the smallest riser worth snapping onto.
	StepProbeLift: number,
	StepProbeSamples: number,
	StepProbeMinStep: number,
	-- Distance the step-up scan reaches forward from the character's centre. It
	-- must clear the R6 torso half-depth (~1.0 stud) AND one simulation step of
	-- travel at full speed, otherwise the probe stops inside the character's own
	-- torso and the step is never detected until the character has already
	-- collided with it.
	StepProbeDistance: number,
	-- Enables snapping down onto stairs instead of briefly going airborne.
	StepDownEnabled: boolean,

	-- Collision probing (studs).
	CollisionRadius: number,
	GroundProbeDistance: number,
	WallProbeLookahead: number,
	MaxWallSlideIterations: number,
	MaxSlopeAngleDeg: number,
	MaxStepHeight: number,
	StepHeightMapUnits: number,

	MaxDeltaTime: number,
}

--[=[
	Gaussian-style exponential integration constant. DOOM applies
	`v = v * 0.90625 + thrust` every tic, which is an exact discrete decay; the
	equivalent continuous rate is -ln(0.90625) * 35 = 3.445 /s. Solving
	`thrustRate / rate = terminal speed` gives the matching continuous thrust:
	  3.445 * 16.6667 = 57.4 mu/s^2 = 4.79 studs/s^2.
	Using the closed form keeps the result bit-identical at any FPS.
]=]
local GROUND_DECAY_PER_TICK = 0.90625
local RUN_TERMINAL_MU_PER_TICK = (50 * 2048 / 65536) / (1 - GROUND_DECAY_PER_TICK)

local RUN_SPEED_STUDS = RUN_TERMINAL_MU_PER_TICK * TICRATE / MU
local WALK_SPEED_STUDS = RUN_SPEED_STUDS * (25 / 50)

-- Ratios from g_game.c: sidemove[1]/forwardmove[1] = 40/50, sidemove[0]/forwardmove[0] = 24/25.
local RUN_STRAFE_RATIO = 40 / 50
local WALK_STRAFE_RATIO = 24 / 25

-- SR40 diagonal: both axes at full thrust simultaneously.
local RUN_DIAGONAL_MU_PER_TICK =
	math.sqrt(RUN_TERMINAL_MU_PER_TICK ^ 2 + (RUN_TERMINAL_MU_PER_TICK * RUN_STRAFE_RATIO) ^ 2)
local WALK_DIAGONAL_MU_PER_TICK =
	math.sqrt((8 + 1 / 3) ^ 2 + (8 + 1 / 3) ^ 2 * WALK_STRAFE_RATIO ^ 2)

--[=[
	Quake constants mapped onto our run speed (see ScaleConfig for the rationale):
	320 Quake units/s == one full ground run speed, so
	  QuakeUnitsPerStud = 320 / run_speed_studs
	  add-speed cap 30 u/s -> 30 * studs_per_quake_unit
]=]
local QUAKE_REFERENCE_WISH_SPEED = 320
local QUAKE_AIR_ACCELERATE = 10
local QUAKE_ADD_SPEED_CAP_UNITS = 30
local QUAKE_UNITS_PER_STUD = QUAKE_REFERENCE_WISH_SPEED / RUN_SPEED_STUDS
local QUAKE_WISH_SPEED_STUDS = QUAKE_REFERENCE_WISH_SPEED / QUAKE_UNITS_PER_STUD
local QUAKE_ADD_SPEED_CAP_STUDS = QUAKE_ADD_SPEED_CAP_UNITS / QUAKE_UNITS_PER_STUD

local MovementConfig: MovementConfigType = {
	-- Classic DOOM simulation rate; used only to express per-tic constants.
	ReferenceTickRate = TICRATE,

	-- Always-run with an explicit walk key, matching GZDoom's default (spec 3.1).
	AlwaysRunDefault = true,
	WalkToggleEnabled = true,

	RunForwardSpeed = RUN_SPEED_STUDS,
	-- DOOM moves backward at the same thrust as forward (`forward -= forwardmove[speed]`).
	RunBackwardSpeed = RUN_SPEED_STUDS,
	RunStrafeSpeed = RUN_SPEED_STUDS * RUN_STRAFE_RATIO,

	WalkForwardSpeed = WALK_SPEED_STUDS,
	WalkBackwardSpeed = WALK_SPEED_STUDS,
	WalkStrafeSpeed = WALK_SPEED_STUDS * WALK_STRAFE_RATIO,

	RunForwardMove = 50,
	RunStrafeMove = 40,
	WalkForwardMove = 25,
	WalkStrafeMove = 24,
	MaxPlayerMove = 50,

	DiagonalMode = "ClassicAdditive",
	MaxRunDiagonalSpeed = RUN_DIAGONAL_MU_PER_TICK * TICRATE / MU,
	MaxWalkDiagonalSpeed = WALK_DIAGONAL_MU_PER_TICK * TICRATE / MU,

	-- Verbatim DOOM friction: 0xE800 / 0x10000.
	GroundFrictionPerTick = GROUND_DECAY_PER_TICK,
	-- Below STOPSPEED (0x1000 = 1/16 mu/tic) DOOM zeroes horizontal momentum.
	StopSpeedThreshold = (1 / 16) * TICRATE / MU,

	-- Quake PM_AirAccelerate constants, scaled as documented in ScaleConfig.
	AirAccelerate = QUAKE_AIR_ACCELERATE,
	AirAddSpeedCap = QUAKE_ADD_SPEED_CAP_STUDS,
	-- Cap applied to the wish speed used inside the formula. Quake uses the full
	-- wish speed; it is exposed separately so it can be tuned without hiding it.
	AirWishSpeedCap = QUAKE_WISH_SPEED_STUDS,
	--[=[
		Emergency air speed limit ONLY, exactly as spec 3.3 requires: Quake does
		not cap total air speed ("жёсткого капа общей скорости в воздухе нет,
		кроме sv_maxvelocity как аварийного предела"). The growth from air-strafing
		comes from the per-step addspeed cap above, not from a total-speed ceiling.
		sv_maxvelocity = 2000 Quake units/s -> 2000/320 = 6.25x our run speed,
		i.e. 303.8 studs/s: reachable only by deliberate long speed-jumping, and it
		exists only to stop runaway values from physics glitches.
	]=]
	MaxAirSpeed = RUN_SPEED_STUDS * (2000 / QUAKE_REFERENCE_WISH_SPEED),
	-- Quake applies NO air friction (there is no friction call while airborne),
	-- and adding any here measurably kills bunny-hop momentum: 0.998/tic would
	-- bleed 6.8% of speed per second. The nerf this project wants is the hard
	-- MaxAirSpeed ceiling above, not a drag term, so air friction is neutral.
	AirFrictionPerTick = 1.0,
	QuakeWishSpeedStuds = QUAKE_WISH_SPEED_STUDS,

	-- Fixed 120 Hz simulation: half a 60 FPS frame, so no frame ever needs more
	-- than one or two physics steps and mouse deltas distribute evenly.
	FixedStepHz = 120,
	MaxStepsPerFrame = 8,
	MaxAccumulatedSeconds = 0.25,

	JumpEnabled = true,
	-- Holding Space re-jumps on landing (Quake-style auto-bhop, custom adaptation).
	AutoBhopEnabled = true,
	--[=[
		spec 3.1 item 5: jumping is a CUSTOM ADAPTATION, not a DOOM value.
		Classic DOOM has no jump at all. Sized from v = sqrt(2 * g * h) with
		Roblox gravity 196.2, using a 4.5-stud apex (~0.9 character heights on the
		5-stud R6 rig, so a jump clears a low ledge and nothing more):
		    h = 4.5 studs  ->  v = 42.02 studs/s
		    air time       = 0.428 s
		    flat reach     = 0.428 * 48.61 = 20.8 studs at full run speed
		Doom's own vertical launch constant is 8 map units/tic = 23.3 studs/s,
		which only clears 1.4 studs and is not playable in Roblox.

		The apex was previously 9 studs; it was halved after in-Studio testing
		because a 1.8-character-height hop read as floaty rather than DOOM-like.
	]=]
	JumpVelocity = math.sqrt(2 * GRAVITY_STUDS * 2.5),
	CoyoteTime = 0.09,
	JumpBufferTime = 0.10,
	CrouchEnabled = false,
	-- The project owns its own gravity: the controller writes vertical velocity
	-- every fixed step, so Workspace.Gravity is never the source of truth.
	Gravity = GRAVITY_STUDS,

	--[=[
		ONE-PART BODY GEOMETRY
		----------------------
		The body is a single part sized like the GoldSrc player hull, converted at
		13.2 units per stud: 32 x 72 x 32 units = 2.42 x 5.45 x 2.42 studs. A
		GoldSrc hull is 72 units tall, which at this scale is 5.45 studs -- close
		enough to the old R6 height that the whole arena still reads correctly.

		Everything geometric is derived from these three numbers, so there is no
		chance of the "soles offset", the "clearance" and the "body height" drifting
		apart again. That drift is exactly what produced the broken step-up.
	]=]
	BodyWidth = 32 / 13.2,
	BodyHeight = 72 / 13.2,
	BodyDepth = 32 / 13.2,
	SinglePartBody = true,
	-- A one-part body's centre is half its height above the soles.
	FeetOffset = (72 / 13.2) * 0.5,
	-- Standing clearance equals the body height now that the body is ONE part:
	-- soles -> top is exactly BodyHeight. It stays a separate name because the
	-- headroom check and the stature are conceptually different checks, and
	-- conflating them is what produced the "low ceilings read as free" bug on the
	-- old multi-part rig.
	ClearanceHeight = 72 / 13.2,
	StandingHeight = 72 / 13.2,
	-- The scan samples height every MaxStepHeight/Samples studs (~0.083 at 12),
	-- which resolves any plausible riser; Lift keeps the lowest ray just clear of
	-- the floor the character is standing on.
	StepProbeLift = 0.01,
	StepProbeSamples = 12,
	StepProbeMinStep = 0.08,
	-- 1.0 (torso half-depth) + 1.0 of lead. At 13.2 u/stud the parkour mode runs
	-- 24.24 studs/s over 100 Hz (0.242 studs per step) and the campaign 44.19
	-- studs/s over 60 Hz (0.737 studs per step), so 2.0 covers contact in both.
	StepProbeDistance = 2.0,
	StepDownEnabled = true,

	-- Half the 2.42-stud body width, plus a small margin: probes start on the
	-- body's own silhouette instead of 0.5 studs outside it (too wide) or inside
	-- it (too narrow), which is what made the character catch on wall corners.
	CollisionRadius = (32 / 13.2) * 0.5 + 0.06,
	GroundProbeDistance = 2.25,
	WallProbeLookahead = 0.35,
	MaxWallSlideIterations = 3,
	MaxSlopeAngleDeg = 46,
	--[=[
		Automatic step-up height, shared by BOTH modes.
		------------------------------------------------
		GoldSrc's reference step is 18 units (pm_movevars stepSize) = 1.364 studs
		at 13.2 u/stud, which is also the KZ/CS climb the parkour mode needs.
		DOOM's 24-unit traverse limit equals 1.818 studs and is the number the
		first specification called too high for Roblox. 18 units is the midpoint
		that satisfies both: curbs and stairs are automatic in the campaign, and
		the parkour mode gets an honest CS-like mount height.
	]=]
	MaxStepHeight = 18 / MU,
	StepHeightMapUnits = 18,

	MaxDeltaTime = 0.25,
}

return table.freeze(MovementConfig)
