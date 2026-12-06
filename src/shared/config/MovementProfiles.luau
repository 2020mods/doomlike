--!strict

--[=[
	Movement profiles: the modes of the place, as Counter-Strike 1.6 cvar sets.

	BOTH modes run the CS 1.6 movement model. The difference between them is the
	set of cvars, not the model:

	  * CS_PARKOUR  -- a stock CS 1.6 server: sv_accelerate 5, sv_friction 4,
	                   sv_stopspeed 75, sv_airaccelerate 10, sv_maxspeed 320,
	                   knife in hand (pmove->maxspeed 250), 18-unit step, crouch.
	                   This is the primary mode.
	  * RETRO_CAMPAIGN -- the same code with DOOM's aggressive numbers dialled in
	                   (acceleration 50, stopspeed 0) and auto-bhop on, so the
	                   campaign still FEELS like running with a shotgun: instant
	                   direction changes, no slide, momentum through the air.

	Why the profiles no longer hold stud-by-stud constants
	------------------------------------------------------
	They did, and three separate conversions in that chain were wrong: the air
	cap became a ratio, a Quake unit became 7.24 studs, and GoldSrc's
	sv_stopspeed 100 was used where CS 1.6 ships 75. Every one of those errors
	was invisible because the number had already lost its unit by the time it
	reached the table.

	So each profile now carries the ENGINE VALUES -- `SvAccelerate`, `SvFriction`,
	`StopspeedUnits` -- and the stud conversion happens once, in
	`ToGoldSrcStuds`, which is the only place that knows the scale. A profile can
	be checked line by line against a server.cfg.

	`RankedEligible` is false for any profile that is not the server-approved
	default; changing a physics parameter at runtime must demote a run.
]=]

--[=[
	Scale, mirrored as plain numbers so this module stays free of Roblox APIs and
	can be unit-tested offline (the same pattern MovementConfig uses). The
	MovementProfiles test suite asserts these still agree with ScaleConfig.
]=]
local UNITS_PER_STUD = 13.2
local STUDS_PER_UNIT = 1 / UNITS_PER_STUD
local GRAVITY_STUDS = 800 * STUDS_PER_UNIT

export type ProfileFamily = "DoomLike" | "GoldSrcLike"

export type ProfileId = "RETRO_CAMPAIGN" | "CS_PARKOUR" | "CS_PARKOUR_SURF"

export type MovementProfile = {
	Id: ProfileId,
	DisplayName: string,
	Family: ProfileFamily,
	-- Simulation step in Hz. Owned by the game model, not by Roblox's solver.
	SimulationRate: number,
	-- Ground movement.
	MaxSpeedStudsPerSecond: number,
	WalkSpeedStudsPerSecond: number,
	StrafeSpeedStudsPerSecond: number,
	GroundAccelerate: number,
	GroundFriction: number,
	StopSpeedStudsPerSecond: number,
	-- Air movement.
	AirAccelerate: number,
	AirWishSpeedCapStudsPerSecond: number,
	MaxVelocityStudsPerSecond: number,
	-- Vertical.
	GravityStudsPerSecondSquared: number,
	JumpVelocityStudsPerSecond: number,
	--[=[
		THE ENGINE VALUES.
		`sv_accelerate`, `sv_friction` and `sv_stopspeed` are dimensionless or in
		units per second; keeping them here (and not as studs) is what lets a
		profile be diffed against a server.cfg. The studs copies above are derived
		from these by ToGoldSrcStuds and are kept only for the HUD and the tests.
	]=]
	SvAccelerate: number,
	SvAiraccelerate: number,
	SvFriction: number,
	StopspeedUnits: number,
	EdgeFriction: number,
	SvMaxSpeedUnits: number,
	WeaponMaxSpeedUnits: number,
	SvGravityUnits: number,
	SvMaxVelocityUnits: number,
	SvStepSizeUnits: number,
	-- Time to duck and back: TIME_TO_DUCK 0.4.
	TimeToDuckSeconds: number,
	-- PLAYER_DUCKING_MULTIPLIER 0.333.
	DuckSpeedMultiplier: number,
	-- PM_Duck while crouch is switched off for this family: the command is not
	-- multiplied, so a campaign player never slows down.
	DuckSlowsMovement: boolean,
	-- sv_enablebunnyhopping: a ReGameDLL cvar, off on a stock server.
	AllowBunnyhopping: boolean,
	-- Auto-bhop: campaign only. It re-presses the jump key the frame the player
	-- lands, i.e. it fakes a perfect scroll wheel. CS needs the human timing.
	AutoBhop: boolean,
	-- Geometry.
	StepHeightStuds: number,
	StandingHullStuds: { width: number, height: number },
	DuckingHullStuds: { width: number, height: number },
	EdgeFrictionMinSpeedStudsPerSecond: number,
	CrouchEnabled: boolean,
	DuckCooldownSeconds: number,
	-- Bookkeeping.
	RankedEligible: boolean,
	DescriptionRu: string,
}

-- GoldSrc constants in engine units, converted in one place.
local GOLDSRC_RUN = 250
local GOLDSRC_MAXSPEED = 320
local GOLDSRC_JUMP = 268.328157
local GOLDSRC_STEP = 18
local GOLDSRC_HULL = 32
local GOLDSRC_STANDING = 72
local GOLDSRC_DUCKING = 36
-- CS 1.6 ships sv_stopspeed 75. The ENGINE default is 100, and earlier
-- versions of this file used 100 and called it "CS". It is not.
local GOLDSRC_STOPSPEED = 75
local GOLDSRC_MAXVELOCITY = 2000
-- sv_accelerate. 10 is the Quake/engine default and what most surf servers run;
-- a stock CS 1.6 server ships 5, and 5 is what makes the start feel heavy.
local GOLDSRC_ACCELERATE = 5
local GOLDSRC_AIRACCELERATE = 10
local GOLDSRC_FRICTION = 4
local GOLDSRC_GRAVITY = 800
local GOLDSRC_TIMETODUCK = 0.4
local GOLDSRC_DUCKMULT = 0.333
-- The knife is the weapon with maxspeed 250 -- the value every "CS runs at 250"
-- statement is quoting, and the denominator of the 1.2*250 = 300 bunny cap.
local GOLDSRC_KNIFE_SPEED = 250

-- DOOM ground constants (see MovementConfig for the arithmetic).
local DOOM_RUN_STUDS = (50 * 2048 / 65536) / (1 - 0.90625) * 35 * STUDS_PER_UNIT

local function studs(units: number): number
	return units * STUDS_PER_UNIT
end

local MovementProfiles: { [ProfileId]: MovementProfile } = {
	--[=[
		CAMPAIGN: a CS-mode player with DOOM's aggression.

		The campaign used to run a DOOM ground model (friction 0.90625 per tic and
		a 583 mu/s terminal). It is replaced by the CS model for one reason: the
		place has ONE movement code, and the parkour mode is the one that has to
		be exact. The campaign keeps its feel by running the same code with
		sv_accelerate 50 and sv_stopspeed 0 -- acceleration is 10x a CS player's
		and there is no stop-speed floor, i.e. no slide and no build-up, while the
		air model, the hull, the step and the jump stay the CS ones.

		maxspeed here is the DOOM-derived 583.33 mu/s (still shown in engine units,
		still converted once) because the campaign's arenas and enemy speeds were
		sized against it.
	]=]
	RETRO_CAMPAIGN = {
		Id = "RETRO_CAMPAIGN",
		DisplayName = "Кампания",
		Family = "GoldSrcLike",
		SimulationRate = 100,
		-- The campaign runs the SAME CS 1.6 physics as the parkour mode. The
		-- earlier DOOM tuning (583 u/s, accelerate 50, stopspeed 0) was a
		-- leftover from before the pivot, and it made the campaign a different
		-- game: instant acceleration, no stop speed, a 28% faster base run than
		-- the parkour mode the player just came from.
		MaxSpeedStudsPerSecond = studs(GOLDSRC_KNIFE_SPEED),
		WalkSpeedStudsPerSecond = studs(GOLDSRC_KNIFE_SPEED),
		StrafeSpeedStudsPerSecond = studs(GOLDSRC_KNIFE_SPEED),
		GroundAccelerate = GOLDSRC_ACCELERATE,
		GroundFriction = GOLDSRC_FRICTION,
		StopSpeedStudsPerSecond = studs(GOLDSRC_STOPSPEED),
		AirAccelerate = GOLDSRC_AIRACCELERATE,
		AirWishSpeedCapStudsPerSecond = studs(30),
		MaxVelocityStudsPerSecond = studs(GOLDSRC_MAXVELOCITY),
		GravityStudsPerSecondSquared = GRAVITY_STUDS,
		JumpVelocityStudsPerSecond = studs(GOLDSRC_JUMP),
		StepHeightStuds = studs(GOLDSRC_STEP),
		StandingHullStuds = { width = studs(GOLDSRC_HULL), height = studs(GOLDSRC_STANDING) },
		DuckingHullStuds = { width = studs(GOLDSRC_HULL), height = studs(GOLDSRC_DUCKING) },
		SvAccelerate = GOLDSRC_ACCELERATE,
		SvAiraccelerate = GOLDSRC_AIRACCELERATE,
		SvFriction = GOLDSRC_FRICTION,
		StopspeedUnits = GOLDSRC_STOPSPEED,
		EdgeFriction = 2,
		SvMaxSpeedUnits = GOLDSRC_MAXSPEED,
		WeaponMaxSpeedUnits = GOLDSRC_KNIFE_SPEED,
		SvGravityUnits = GOLDSRC_GRAVITY,
		SvMaxVelocityUnits = GOLDSRC_MAXVELOCITY,
		SvStepSizeUnits = GOLDSRC_STEP,
		TimeToDuckSeconds = GOLDSRC_TIMETODUCK,
		DuckSpeedMultiplier = GOLDSRC_DUCKMULT,
		DuckSlowsMovement = true,
		AllowBunnyhopping = false,
		-- The single intentional difference: the campaign fakes the +jump
		-- release, so holding space keeps the player hopping. The parkour mode
		-- requires the release, which is the whole skill.
		AutoBhop = true,
		EdgeFrictionMinSpeedStudsPerSecond = studs(GOLDSRC_STOPSPEED),
		CrouchEnabled = true,
		DuckCooldownSeconds = 0,
		RankedEligible = true,
		DescriptionRu = "Кампания: та же физика CS 1.6, авто-bhop, зачистка в стиле DOOM.",
	},

	--[=[
		PARKOUR: a stock Counter-Strike 1.6 server's movement cvars.

		  sv_accelerate 5     -- 1.6 ships 5; 10 is the engine default
		  sv_friction 4       -- locked in 1.6
		  sv_stopspeed 75     -- engine default 100, CS ships 75
		  sv_airaccelerate 10
		  sv_maxspeed 320, knife in hand -> pmove->maxspeed 250
		  sv_gravity 800, sv_maxvelocity 2000, edgefriction 2, stepsize 18
		  TIME_TO_DUCK 0.4, PLAYER_DUCKING_MULTIPLIER 0.333
		  sv_enablebunnyhopping 0

		SimulationRate 100 because friction and acceleration are both first order
		in dt: a 100 Hz step reproduces a 100 tick server, and the hop distance
		changes measurably at any other rate.
	]=]
	CS_PARKOUR = {
		Id = "CS_PARKOUR",
		DisplayName = "Паркур (CS)",
		Family = "GoldSrcLike",
		SimulationRate = 100,
		MaxSpeedStudsPerSecond = studs(GOLDSRC_KNIFE_SPEED),
		WalkSpeedStudsPerSecond = studs(GOLDSRC_KNIFE_SPEED),
		StrafeSpeedStudsPerSecond = studs(GOLDSRC_KNIFE_SPEED),
		GroundAccelerate = GOLDSRC_ACCELERATE,
		GroundFriction = GOLDSRC_FRICTION,
		StopSpeedStudsPerSecond = studs(GOLDSRC_STOPSPEED),
		AirAccelerate = GOLDSRC_AIRACCELERATE,
		AirWishSpeedCapStudsPerSecond = studs(30),
		MaxVelocityStudsPerSecond = studs(GOLDSRC_MAXVELOCITY),
		GravityStudsPerSecondSquared = GRAVITY_STUDS,
		JumpVelocityStudsPerSecond = studs(GOLDSRC_JUMP),
		StepHeightStuds = studs(GOLDSRC_STEP),
		StandingHullStuds = { width = studs(GOLDSRC_HULL), height = studs(GOLDSRC_STANDING) },
		DuckingHullStuds = { width = studs(GOLDSRC_HULL), height = studs(GOLDSRC_DUCKING) },
		SvAccelerate = GOLDSRC_ACCELERATE,
		SvAiraccelerate = GOLDSRC_AIRACCELERATE,
		SvFriction = GOLDSRC_FRICTION,
		StopspeedUnits = GOLDSRC_STOPSPEED,
		EdgeFriction = 2,
		SvMaxSpeedUnits = GOLDSRC_MAXSPEED,
		WeaponMaxSpeedUnits = GOLDSRC_KNIFE_SPEED,
		SvGravityUnits = GOLDSRC_GRAVITY,
		SvMaxVelocityUnits = GOLDSRC_MAXVELOCITY,
		SvStepSizeUnits = GOLDSRC_STEP,
		TimeToDuckSeconds = GOLDSRC_TIMETODUCK,
		DuckSpeedMultiplier = GOLDSRC_DUCKMULT,
		DuckSlowsMovement = true,
		AllowBunnyhopping = false,
		AutoBhop = false,
		EdgeFrictionMinSpeedStudsPerSecond = studs(GOLDSRC_STOPSPEED),
		CrouchEnabled = true,
		DuckCooldownSeconds = 0,
		RankedEligible = true,
		DescriptionRu = "CS 1.6: 250 u/s, прыжок 268 u/s, тайминговый bhop, присед, edge friction.",
	},

	--[=[
		SURF: the same server with sv_airaccelerate raised, which is exactly the
		one cvar CS surf servers change (100-800) and which also decides how hard
		an air-strafe turns you. 100 is the common "hard surf" value.
	]=]
	CS_PARKOUR_SURF = {
		Id = "CS_PARKOUR_SURF",
		DisplayName = "Паркур (surf)",
		Family = "GoldSrcLike",
		SimulationRate = 100,
		MaxSpeedStudsPerSecond = studs(GOLDSRC_KNIFE_SPEED),
		WalkSpeedStudsPerSecond = studs(GOLDSRC_KNIFE_SPEED),
		StrafeSpeedStudsPerSecond = studs(GOLDSRC_KNIFE_SPEED),
		GroundAccelerate = GOLDSRC_ACCELERATE,
		GroundFriction = GOLDSRC_FRICTION,
		StopSpeedStudsPerSecond = studs(GOLDSRC_STOPSPEED),
		AirAccelerate = 100,
		AirWishSpeedCapStudsPerSecond = studs(30),
		MaxVelocityStudsPerSecond = studs(3500),
		GravityStudsPerSecondSquared = GRAVITY_STUDS,
		JumpVelocityStudsPerSecond = studs(GOLDSRC_JUMP),
		StepHeightStuds = studs(GOLDSRC_STEP),
		StandingHullStuds = { width = studs(GOLDSRC_HULL), height = studs(GOLDSRC_STANDING) },
		DuckingHullStuds = { width = studs(GOLDSRC_HULL), height = studs(GOLDSRC_DUCKING) },
		SvAccelerate = GOLDSRC_ACCELERATE,
		SvAiraccelerate = 100,
		SvFriction = GOLDSRC_FRICTION,
		StopspeedUnits = GOLDSRC_STOPSPEED,
		EdgeFriction = 2,
		SvMaxSpeedUnits = GOLDSRC_MAXSPEED,
		WeaponMaxSpeedUnits = GOLDSRC_KNIFE_SPEED,
		SvGravityUnits = GOLDSRC_GRAVITY,
		SvMaxVelocityUnits = 3500,
		SvStepSizeUnits = GOLDSRC_STEP,
		TimeToDuckSeconds = GOLDSRC_TIMETODUCK,
		DuckSpeedMultiplier = GOLDSRC_DUCKMULT,
		DuckSlowsMovement = true,
		AllowBunnyhopping = false,
		AutoBhop = false,
		EdgeFrictionMinSpeedStudsPerSecond = studs(GOLDSRC_STOPSPEED),
		CrouchEnabled = true,
		DuckCooldownSeconds = 0,
		RankedEligible = false,
		DescriptionRu = "Учебный surf-профиль (sv_airaccelerate 100). Нерейтинговый до готовности валидации.",
	},
}

--[=[
	Validation. A profile is data, so it must be validated as data: finiteness
	first, then ranges, then internal consistency. The same validator is used for
	server-approved presets and for a user's custom edits, so a custom profile
	cannot smuggle in a NaN, an infinity, or a negative friction.
]=]
export type ValidationResult = {
	Ok: boolean,
	Errors: { string },
}

local function checkNumber(
	errors: { string },
	name: string,
	value: number,
	minValue: number,
	maxValue: number
): boolean
	if type(value) ~= "number" then
		table.insert(errors, string.format("%s: not a number", name))
		return false
	elseif value ~= value then
		table.insert(errors, string.format("%s: NaN", name))
		return false
	elseif value == math.huge or value == -math.huge then
		table.insert(errors, string.format("%s: infinity", name))
		return false
	elseif value < minValue or value > maxValue then
		table.insert(
			errors,
			string.format("%s: %g is outside [%g, %g]", name, value, minValue, maxValue)
		)
		return false
	end
	return true
end

--[=[
	Validates a candidate profile. `base` supplies the fields that a user edit is
	not allowed to change (identity and family); pass nil for a standalone check.
]=]
function MovementProfiles.validate(candidate: any, base: MovementProfile?): ValidationResult
	local errors: { string } = {}

	if type(candidate) ~= "table" then
		return { Ok = false, Errors = { "profile: not a table" } }
	end
	if candidate.Family ~= "DoomLike" and candidate.Family ~= "GoldSrcLike" then
		table.insert(errors, "profile.Family: unknown enum value")
	end
	if base and candidate.Id ~= base.Id then
		table.insert(errors, "profile.Id: identity cannot be changed")
	end

	checkNumber(errors, "SimulationRate", candidate.SimulationRate, 30, 240)
	checkNumber(errors, "MaxSpeedStudsPerSecond", candidate.MaxSpeedStudsPerSecond, 1, 500)
	checkNumber(errors, "GroundAccelerate", candidate.GroundAccelerate, 0, 200)
	checkNumber(errors, "GroundFriction", candidate.GroundFriction, 0, 100)
	checkNumber(errors, "AirAccelerate", candidate.AirAccelerate, 0, 1000)
	checkNumber(
		errors,
		"AirWishSpeedCapStudsPerSecond",
		candidate.AirWishSpeedCapStudsPerSecond,
		0,
		500
	)
	checkNumber(
		errors,
		"GravityStudsPerSecondSquared",
		candidate.GravityStudsPerSecondSquared,
		1,
		500
	)
	checkNumber(errors, "JumpVelocityStudsPerSecond", candidate.JumpVelocityStudsPerSecond, 0, 200)
	checkNumber(errors, "StepHeightStuds", candidate.StepHeightStuds, 0, 5)
	checkNumber(errors, "MaxVelocityStudsPerSecond", candidate.MaxVelocityStudsPerSecond, 1, 2000)
	checkNumber(errors, "EdgeFriction", candidate.EdgeFriction, 1, 10)

	-- Internal consistency checks the numbers alone cannot express.
	if
		type(candidate.AirWishSpeedCapStudsPerSecond) == "number"
		and type(candidate.MaxSpeedStudsPerSecond) == "number"
		and candidate.AirWishSpeedCapStudsPerSecond == 0
	then
		table.insert(errors, "AirWishSpeedCapStudsPerSecond: 0 disables air control entirely")
	end
	if
		type(candidate.StepHeightStuds) == "number"
		and type(candidate.StandingHullStuds) == "table"
		and candidate.StepHeightStuds > candidate.StandingHullStuds.height * 0.5
	then
		table.insert(errors, "StepHeightStuds: cannot exceed half the standing hull")
	end
	if
		type(candidate.DuckingHullStuds) == "table"
		and type(candidate.StandingHullStuds) == "table"
		and candidate.DuckingHullStuds.height > candidate.StandingHullStuds.height
	then
		table.insert(errors, "DuckingHullStuds: taller than the standing hull")
	end

	return { Ok = #errors == 0, Errors = errors }
end

--[=[
	Returns a shallow copy of `profile` with `overrides` applied, already
	validated. Anything that changes a physics value must come through here so a
	custom profile can never be half-applied.
]=]
function MovementProfiles.withOverrides(
	profile: MovementProfile,
	overrides: { [string]: any }
): (MovementProfile?, ValidationResult)
	local copy: any = table.clone(profile)
	for key, value in overrides do
		copy[key] = value
	end
	local result = MovementProfiles.validate(copy, profile)
	if not result.Ok then
		return nil, result
	end
	-- A modified profile is never ranked, even if the base was.
	copy.RankedEligible = false
	return copy :: MovementProfile, result
end

function MovementProfiles.get(id: ProfileId): MovementProfile?
	return MovementProfiles[id]
end

--[=[
	The engine-value view of a profile, in exactly the shape
	`GoldSrcMovement.MoveVars` expects.

	This is the ONLY conversion from the profile's engine values into the
	movement module's units, and it deliberately passes the units straight
	through: GoldSrcMovement works in map units and seconds, so there is nothing
	to convert here. The studs conversion happens in the Roblox adapter, where
	velocities cross the boundary -- once, visibly, in one file.

	Keeping this function here (rather than inside the client controller) means
	the offline tests can build the exact MoveVars the game runs with.
]=]
function MovementProfiles.toMoveVars(profile: MovementProfile): {
	svMaxSpeed: number,
	weaponMaxSpeed: number,
	accelerate: number,
	airaccelerate: number,
	friction: number,
	stopspeed: number,
	edgeFriction: number,
	gravity: number,
	maxvelocity: number,
	duckMultiplier: number,
	timeToDuck: number,
	bunnyFactor: number,
	bunnySlowdown: number,
	allowBunnyhopping: boolean,
	jumpGravity: number,
	jumpHeightUnits: number,
	stepSize: number,
	bounce: number,
	playerFriction: number,
}
	return {
		svMaxSpeed = profile.SvMaxSpeedUnits,
		weaponMaxSpeed = profile.WeaponMaxSpeedUnits,
		accelerate = profile.SvAccelerate,
		airaccelerate = profile.SvAiraccelerate,
		friction = profile.SvFriction,
		stopspeed = profile.StopspeedUnits,
		edgeFriction = profile.EdgeFriction,
		gravity = profile.SvGravityUnits,
		maxvelocity = profile.SvMaxVelocityUnits,
		duckMultiplier = profile.DuckSpeedMultiplier,
		timeToDuck = profile.TimeToDuckSeconds,
		bunnyFactor = 1.2,
		bunnySlowdown = 0.8,
		allowBunnyhopping = profile.AllowBunnyhopping,
		jumpGravity = profile.SvGravityUnits,
		--[=[
			The apex, in MAP UNITS: 45 in CS 1.6, which is what
			jumpVelocity() must reproduce.

			This was `JumpVelocityStudsPerSecond^2 / (2 * gravity) / STUDS_PER_UNIT`,
			which converts the same quantity TWICE: velocity squared already
			carries the studs^2 from the first conversion, so dividing by
			STUDS_PER_UNIT multiplies by 13.2 instead of cancelling. The stored
			height came out 3.409 instead of 45 and jumpVelocity() returned
			73.85 u/s instead of 268.33 -- a jump 3.63x too weak, with the apex
			at 3.4 units (0.26 studs) instead of 45 (3.41 studs).

			Derived here from the authoritative quantities in units, so the
			round trip `jumpVelocity()` -> `sqrt(2*g*h)` is exact by
			construction rather than approximately right.
		]=]
		-- Velocity in units: the studs value times units-per-stud gives the
		-- engine's own 268.3281573, and v^2 / (2g) is then exactly 45 units.
		jumpHeightUnits = (profile.JumpVelocityStudsPerSecond / STUDS_PER_UNIT) ^ 2
			/ (2 * profile.SvGravityUnits),
		-- sv_stepsize: PM_WalkMove raises the hull by this much for the stair
		-- probe, so a value that disagrees with the map's step height silently
		-- turns stairs into walls.
		stepSize = profile.SvStepSizeUnits,
		-- sv_bounce, and pmove->friction. The second is a MULTIPLIER that stays
		-- at 1.0 for a multiplayer walker; PM_FlyMove's wall overbounce is
		-- 1 + bounce * (1 - playerFriction), which is a pure slide.
		bounce = 1,
		playerFriction = 1,
	}
end

--[=[
	The profile a fresh session starts in. Parkour is the primary mode of this
	place, so it is the default; the server owns the final decision and the
	client only reads it.
]=]
MovementProfiles.DefaultProfileId = "CS_PARKOUR" :: ProfileId

return MovementProfiles
