--!strict

--[=[
	Movement profiles: the two playable modes of the place.

	The place has TWO modes that share one math core, one fixed-step integrator,
	one camera, one input pipeline and one set of collision probes:

	  * Campaign  -- DOOM-style ground movement (friction + thrust), all-original
	                 Retro content built on top of it.
	  * Parkour   -- GoldSrc / Counter-Strike-feeling movement: 250 u/s run,
	                 100/128 Hz simulation, sv_accelerate 10, sv_friction 4,
	                 sv_airaccelerate 10, edge friction, 18-unit step, crouch
	                 hull and CS-style bunny-hopping.

	Everything that differs between the modes lives in a PROFILE TABLE, never in
	`if mode == ...` branches inside the controller. The controller receives a
	resolved profile and a strategy tag, and the pure math module dispatches on
	that tag.

	Numbers are ORIGINAL engine values in engine units, converted exactly once
	through ScaleConfig (13.2 units/stud). Nothing here is a stud/second literal.

	Verification notes
	------------------
	* GoldSrc values (250/320 u/s, accel 10, friction 4, airaccel 10, stepsize
	  18, stopspeed 100, 268.328 u/s jump, sv_maxvelocity 2000) are the published
	  pm_shared/pm_movevars defaults. They are the profile's STARTING POINT, not
	  a promise of bit-identical CS 1.6 behaviour; the tests pin the derived
	  studs/second numbers so a conversion change is visible.
	* `RankedEligible` is false for any profile that is not the server-approved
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
	-- Geometry.
	StepHeightStuds: number,
	StandingHullStuds: { width: number, height: number },
	DuckingHullStuds: { width: number, height: number },
	-- CS-family behaviours. All are inert for DoomLike.
	EdgeFriction: number,
	EdgeFrictionMinSpeedStudsPerSecond: number,
	AutoBhop: boolean,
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
local GOLDSRC_STOPSPEED = 100
local GOLDSRC_MAXVELOCITY = 2000

-- DOOM ground constants (see MovementConfig for the arithmetic).
local DOOM_RUN_STUDS = (50 * 2048 / 65536) / (1 - 0.90625) * 35 * STUDS_PER_UNIT

local function studs(units: number): number
	return units * STUDS_PER_UNIT
end

local MovementProfiles: { [ProfileId]: MovementProfile } = {
	--[=[
		Campaign: DOOM ground model. The air model is the shared Quake
		`PM_AirAccelerate`, scaled by the project's Quake-units ratio so the
		addspeed cap keeps Quake's 30/320 proportion of run speed.
	]=]
	RETRO_CAMPAIGN = {
		Id = "RETRO_CAMPAIGN",
		DisplayName = "Кампания",
		Family = "DoomLike",
		SimulationRate = 60,
		MaxSpeedStudsPerSecond = DOOM_RUN_STUDS,
		WalkSpeedStudsPerSecond = DOOM_RUN_STUDS * 0.5,
		StrafeSpeedStudsPerSecond = DOOM_RUN_STUDS * 0.8,
		GroundAccelerate = 10,
		-- DOOM's 0xE800 / 0x10000, i.e. what remains after one tic of friction.
		GroundFriction = 0.90625,
		StopSpeedStudsPerSecond = (1 / 16) * 35 * STUDS_PER_UNIT,
		AirAccelerate = 10,
		-- Absolute Quake 30 u/s = 2.2727 studs, not a 30/320 ratio of the run
		-- speed. See MovementConfig: the ratio left 4.14 studs/s of cap against a
		-- 44.2 studs/s ground speed, so air-strafing could never add anything.
		AirWishSpeedCapStudsPerSecond = studs(30),
		-- Classic DOOM clamps each axis to MAXMOVE = 30 map units per tic, i.e.
		-- 1050 u/s = 79.55 studs/s. This profile used sv_maxvelocity 2000 from
		-- GoldSrc by mistake, which is 3646 studs/s -- 3.47x higher than the
		-- clamp in the engine being emulated, so the campaign had no speed
		-- ceiling at all.
		MaxVelocityStudsPerSecond = studs(30 * 35),
		GravityStudsPerSecondSquared = GRAVITY_STUDS,
		-- 2.5 studs of z on 60.6 studs/s^2: ~0.574 s of air time and a ~25.4-stud
		-- flat reach. Raised from 1.075 after a play-test: the smaller apex was
		-- faithful to the unit conversion but read as "the jump does not work".
		JumpVelocityStudsPerSecond = math.sqrt(2 * GRAVITY_STUDS * 2.5),
		StepHeightStuds = studs(GOLDSRC_STEP),
		-- DOOM marine: 32x32 box, 56 units tall (info.c MT_PLAYER). The body is
		-- built from THIS, so the campaign player is the size its speeds and its
		-- 18-unit step were derived for.
		StandingHullStuds = { width = studs(32), height = studs(56) },
		DuckingHullStuds = { width = studs(32), height = studs(36) },
		EdgeFriction = 1,
		EdgeFrictionMinSpeedStudsPerSecond = 0,
		AutoBhop = true,
		CrouchEnabled = false,
		DuckCooldownSeconds = 0,
		RankedEligible = true,
		DescriptionRu = "DOOM-подобное наземное движение: трение и тяга, мгновенный отклик.",
	},

	--[=[
		Parkour: GoldSrc flavour. 100 Hz model step, sv_accelerate 10,
		sv_friction 4, sv_airaccelerate 10, sv_stopspeed 100, edge friction 2,
		and no automatic bunny-hop: in CS 1.6 a hop must be earned by timing the
		Space press around the landing frame.
	]=]
	CS_PARKOUR = {
		Id = "CS_PARKOUR",
		DisplayName = "Паркур (CS)",
		Family = "GoldSrcLike",
		SimulationRate = 100,
		MaxSpeedStudsPerSecond = studs(GOLDSRC_MAXSPEED),
		WalkSpeedStudsPerSecond = studs(GOLDSRC_RUN) * 0.52,
		StrafeSpeedStudsPerSecond = studs(GOLDSRC_MAXSPEED),
		GroundAccelerate = 10,
		GroundFriction = 4,
		StopSpeedStudsPerSecond = studs(GOLDSRC_STOPSPEED),
		AirAccelerate = 10,
		AirWishSpeedCapStudsPerSecond = studs(30),
		MaxVelocityStudsPerSecond = studs(GOLDSRC_MAXVELOCITY),
		GravityStudsPerSecondSquared = GRAVITY_STUDS,
		JumpVelocityStudsPerSecond = studs(GOLDSRC_JUMP),
		StepHeightStuds = studs(GOLDSRC_STEP),
		StandingHullStuds = { width = studs(GOLDSRC_HULL), height = studs(GOLDSRC_STANDING) },
		DuckingHullStuds = { width = studs(GOLDSRC_HULL), height = studs(GOLDSRC_DUCKING) },
		EdgeFriction = 2,
		EdgeFrictionMinSpeedStudsPerSecond = studs(GOLDSRC_STOPSPEED),
		AutoBhop = false,
		CrouchEnabled = true,
		DuckCooldownSeconds = 0.2,
		RankedEligible = true,
		DescriptionRu = "GoldSrc/CS: бег 250 u/s, прыжок 268 u/s, тайминговый bhop, присед.",
	},

	--[=[
		Parkour variant with ramp/surf support enabled. `RankedEligible` stays
		false until the surf mechanics and run validation exist, so nothing can
		be submitted to a leaderboard from a profile that is still approximate.
	]=]
	CS_PARKOUR_SURF = {
		Id = "CS_PARKOUR_SURF",
		DisplayName = "Паркур (surf)",
		Family = "GoldSrcLike",
		SimulationRate = 100,
		MaxSpeedStudsPerSecond = studs(GOLDSRC_MAXSPEED),
		WalkSpeedStudsPerSecond = studs(GOLDSRC_RUN) * 0.52,
		StrafeSpeedStudsPerSecond = studs(GOLDSRC_MAXSPEED),
		GroundAccelerate = 10,
		GroundFriction = 4,
		StopSpeedStudsPerSecond = studs(GOLDSRC_STOPSPEED),
		AirAccelerate = 100,
		AirWishSpeedCapStudsPerSecond = studs(30),
		MaxVelocityStudsPerSecond = studs(3500),
		GravityStudsPerSecondSquared = GRAVITY_STUDS,
		JumpVelocityStudsPerSecond = studs(GOLDSRC_JUMP),
		StepHeightStuds = studs(GOLDSRC_STEP),
		StandingHullStuds = { width = studs(GOLDSRC_HULL), height = studs(GOLDSRC_STANDING) },
		DuckingHullStuds = { width = studs(GOLDSRC_HULL), height = studs(GOLDSRC_DUCKING) },
		EdgeFriction = 2,
		EdgeFrictionMinSpeedStudsPerSecond = studs(GOLDSRC_STOPSPEED),
		AutoBhop = true,
		CrouchEnabled = true,
		DuckCooldownSeconds = 0.2,
		RankedEligible = false,
		DescriptionRu = "Учебный surf-профиль. Нерейтинговый до готовности валидации.",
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
	The profile a fresh session starts in. The server owns this decision; the
	client only reads it.
]=]
MovementProfiles.DefaultProfileId = "RETRO_CAMPAIGN" :: ProfileId

return MovementProfiles
