--!strict

--[=[
	Conversion layer between classic DOOM units and Roblox units.

	Classic DOOM works in "map units" and simulation "tics" (35 tics per second,
	see TICRATE in linuxdoom-1.10/doomdef.h). Roblox works in studs and seconds.
	Every original number kept in `src/shared/data` stays in map units / tics and
	is converted here, in exactly one place, before it reaches Roblox code.

	Scale derivation (documented, not guessed):
	  - The DOOM player collision box is radius 16, height 56 map units
	    (linuxdoom-1.10/info.c, MT_PLAYER).
	  - The project character is an R6 Roblox rig, roughly 5 studs tall.
	  - 56 / 12 = 4.67 studs, i.e. a DOOM marine is slightly shorter than the
	    R6 avatar, which keeps DOOM corridors readable in Roblox scale.
	  => MapUnitsPerStud = 12.

	Reference speeds (verified in source / Doom Movement Bible):
	  - forwardmove[1] = 0x32 = 50 is the *input thrust*, not a speed.
	  - With 0.90625 per-tic friction this settles at ~16.67 map units/tic,
	    i.e. ~583.33 map units/s (running). Walking is half of that.
	  - 583.33 / 12 ≈ 48.6 studs/s in Roblox scale.
	These derived values are exposed as `ScaleConfig.Derived` so configs and
	tests can compare the tuned parkour numbers against the original feel.
]=]

local TICRATE = 35

local ScaleConfig = {
	-- Classic DOOM reference tick rate.
	TicsPerSecond = TICRATE,

	-- One Roblox stud expressed in DOOM map units. Frozen for the whole project.
	MapUnitsPerStud = 12,

	-- Roblox studs per DOOM map unit.
	StudsPerMapUnit = 1 / 12,

	-- Reference geometry used to justify the scale (map units / studs).
	PlayerRadiusMapUnits = 16,
	PlayerHeightMapUnits = 56,
	PlayerHeightStuds = 56 / 12,

	-- Reference speeds in original units, kept for documentation and tests.
	-- 50 map units/tic of thrust settles at 50/3 map units per tic.
	PlayerRunSpeedMapUnitsPerTick = 50 / 3,
	PlayerWalkSpeedMapUnitsPerTick = 25 / 3,

	--[=[
		Quake reference. Quake units are NOT map units, and Quake's 320 u/s run
		speed is much slower than DOOM's ~583 mu/s. Rather than mixing the two
		unit systems at face value, the project maps Quake's reference wish speed
		(sv_maxspeed = 320 u/s) onto THIS project's DOOM ground run speed, so every
		relative Quake constant keeps its original ratio:

		    air addspeed cap  30 / 320 = 9.375% of run speed
		    airaccelerate     10 (dimensionless per second)

		That keeps air-strafing exactly as strong relative to ground speed as it
		is in Quake/Source, which is the whole point of the hybrid.
	]=]
	QuakeReferenceWishSpeedUnitsPerSecond = 320,
	QuakeDefaultAirAccelerate = 10,
	QuakeDefaultAirAddSpeedCapUnits = 30,

	-- Frequently used original ranges, in map units.
	MissileRangeMapUnits = 32 * 64, -- MISSILERANGE
	MeleeRangeMapUnits = 64, -- MELEERANGE
	UseRangeMapUnits = 64, -- USERANGE
	BarrelBlastRadiusMapUnits = 128,
	BarrelHitPoints = 20,
	GibHealthFraction = 1, -- gibbed when health < -spawnhealth
}

-- Quake units per Roblox stud, chosen so 320 Quake u/s == the DOOM run speed.
ScaleConfig.QuakeUnitsPerStud = 320
	/ (ScaleConfig.PlayerRunSpeedMapUnitsPerTick * TICRATE * ScaleConfig.StudsPerMapUnit)

-- Derived Roblox-facing values, computed once so nothing drifts.
ScaleConfig.Derived = {
	PlayerRunSpeedStudsPerSecond = ScaleConfig.PlayerRunSpeedMapUnitsPerTick
		* TICRATE
		* ScaleConfig.StudsPerMapUnit,
	PlayerWalkSpeedStudsPerSecond = ScaleConfig.PlayerWalkSpeedMapUnitsPerTick
		* TICRATE
		* ScaleConfig.StudsPerMapUnit,
	-- Only meaningful if you *were* to read Quake units as map units; the real
	-- conversion used by the project is QuakeWishSpeedStudsPerSecond below.
	QuakeSvMaxSpeedStudsIfUnitsWereMapUnits = ScaleConfig.QuakeReferenceWishSpeedUnitsPerSecond
		* ScaleConfig.StudsPerMapUnit,
	MissileRangeStuds = ScaleConfig.MissileRangeMapUnits * ScaleConfig.StudsPerMapUnit,
	MeleeRangeStuds = ScaleConfig.MeleeRangeMapUnits * ScaleConfig.StudsPerMapUnit,
	BarrelBlastRadiusStuds = ScaleConfig.BarrelBlastRadiusMapUnits * ScaleConfig.StudsPerMapUnit,
	-- Quake constants expressed in studs, derived from the ratio above.
	QuakeWishSpeedStudsPerSecond = ScaleConfig.QuakeReferenceWishSpeedUnitsPerSecond
		/ ScaleConfig.QuakeUnitsPerStud,
	QuakeAirAddSpeedCapStudsPerSecond = ScaleConfig.QuakeDefaultAirAddSpeedCapUnits
		/ ScaleConfig.QuakeUnitsPerStud,
}

export type ScaleConfigType = typeof(ScaleConfig)

function ScaleConfig.unitsToStuds(mapUnits: number): number
	return mapUnits * ScaleConfig.StudsPerMapUnit
end

function ScaleConfig.studsToUnits(studs: number): number
	return studs * ScaleConfig.MapUnitsPerStud
end

-- Converts a per-tic velocity (as stored in `info.c`) into studs/second.
function ScaleConfig.unitsPerTickToStudsPerSecond(unitsPerTick: number): number
	return unitsPerTick * TICRATE * ScaleConfig.StudsPerMapUnit
end

function ScaleConfig.unitsPerSecondToStudsPerSecond(unitsPerSecond: number): number
	return unitsPerSecond * ScaleConfig.StudsPerMapUnit
end

function ScaleConfig.studsPerSecondToUnitsPerSecond(studsPerSecond: number): number
	return studsPerSecond * ScaleConfig.MapUnitsPerStud
end

-- Quake units/second -> studs/second (see QuakeUnitsPerStud).
function ScaleConfig.quakeSpeedToStudsPerSecond(unitsPerSecond: number): number
	return unitsPerSecond / ScaleConfig.QuakeUnitsPerStud
end

-- Quake units -> studs for lengths.
function ScaleConfig.quakeUnitsToStuds(quakeUnits: number): number
	return quakeUnits / ScaleConfig.QuakeUnitsPerStud
end

function ScaleConfig.ticsToSeconds(tics: number): number
	return tics / TICRATE
end

function ScaleConfig.secondsToTics(seconds: number): number
	return seconds * TICRATE
end

-- Rounds a tick count up, matching how DOOM state durations behave in practice.
function ScaleConfig.ticsToRoundedSeconds(tics: number): number
	return math.ceil(tics) / TICRATE
end

return table.freeze(ScaleConfig)
