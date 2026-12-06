--!strict

--[=[
	Conversion layer between classic DOOM units and Roblox units.

	Classic DOOM works in "map units" and simulation "tics" (35 tics per second,
	see TICRATE in linuxdoom-1.10/doomdef.h). Roblox works in studs and seconds.
	Every original number kept in `src/shared/data` stays in map units / tics and
	is converted here, in exactly one place, before it reaches Roblox code.

	Scale derivation (documented, not guessed)
	------------------------------------------
	The project must serve TWO movement families, so the scale is the midpoint
	of the two specifications rather than either one of them:

	  * DOOM marine: collision box radius 16, height 56 map units
	    (linuxdoom-1.10/info.c, MT_PLAYER). At 14.4 u/stud (spec #2) that is
	    3.89 studs -- noticeably shorter than an R6 avatar.
	  * GoldSrc hull: 32 x 32 x 72 units (pm_shared). At 12 u/stud (spec #1)
	    that is 6.0 studs -- noticeably taller than an R6 avatar.
	  * An R6 rig is 5.0 studs tall.

	  13.2 u/stud puts the R6 avatar at 66 units, i.e. exactly between the
	  DOOM marine (56) and the GoldSrc hull (72), and splits the difference
	  between 12 and 14.4. Neither family is distorted more than the other.

	  => MapUnitsPerStud = 13.2 (midpoint of 12 and 14.4)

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
	-- Midpoint of the two source specifications (12 and 14.4); see the header.
	MapUnitsPerStud = 13.2,

	-- Roblox studs per DOOM map unit.
	StudsPerMapUnit = 1 / 13.2,

	-- Reference geometry used to justify the scale (map units / studs).
	-- DOOM marine.
	PlayerRadiusMapUnits = 16,
	PlayerHeightMapUnits = 56,
	PlayerHeightStuds = 56 / 13.2,
	-- GoldSrc hull, used by the parkour family.
	GoldSrcHullWidthMapUnits = 32,
	GoldSrcHullStandingHeightMapUnits = 72,
	GoldSrcHullDuckingHeightMapUnits = 36,
	GoldSrcHullStandingHeightStuds = 72 / 13.2,
	-- R6 stature sanity check: 5 studs * 13.2 = 66 units.
	R6HeightStuds = 5,

	-- Gravity, expressed in original units and converted once.
	-- DOOM/ZDoom use 800 map units/s^2; GoldSrc uses sv_gravity 800 as well.
	GravityMapUnitsPerSecondSquared = 800,

	-- Reference speeds in original units, kept for documentation and tests.
	-- 50 map units/tic of thrust settles at 50/3 map units per tic.
	PlayerRunSpeedMapUnitsPerTick = 50 / 3,
	PlayerWalkSpeedMapUnitsPerTick = 25 / 3,

	--[=[
		Air-movement reference.

		The campaign's ground model is DOOM; its AIR model is Quake/Source
		`PM_AirAccelerate`. One constant has to be chosen: the addspeed cap.

		Quake uses 30 u/s, which is 30/320 = 9.4% of sv_maxspeed. Scaling that
		ratio onto DOOM's 583 mu/s run would give ~55 mu/s, i.e. 4.14 studs/s,
		and that is what this project did first. It is wrong for this game:

		  * in Quake, 30 u/s of cap on a 320 u/s run still lets air-strafing ADD
		    speed past the ground maximum. That is the whole point of it;
		  * in the campaign the ground maximum is 583 mu/s = 44.2 studs/s, so a
		    4.14 studs/s cap can never add anything on top of a normal jump.
		    Air-strafing was dead in the campaign, and the note claiming "the same
		    proportion as Quake" described a proportion that does not function.

		The cap is therefore ABSOLUTE Quake units (30 u/s, the real number from
		sv_airaccelerate-era Quake / HL2DM), not a ratio. It sits far below the
		campaign ground speed by design, which is also what GoldSrc does: its air
		cap is a fixed 30 while ground speed is 250-320.
	]=]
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

--[=[
	Quake units -> studs.

	This used to be `320 / run_speed_studs`, i.e. it assumed "320 Quake units/s
	equals the DOOM run speed" and used that to reproduce the addspeed ratio.
	Two problems:

	  * it made a Quake unit 7.24 studs. The parkour mode runs at the REAL
	    GoldSrc 320 u/s = 24.24 studs/s, and through that factor the HUD printed
	    it as 175 u/s -- a number that matches nothing;
	  * the ratio it was there to preserve is gone (see the addspeed note above).

	A Quake unit is a map unit: same 32-unit-wide player corridor, same 8 units
	to a foot, same 16-unit step. GoldSrc IS Quake's successor and its hull is
	32x32x72, exactly the size the parkour mode already uses. So:
	    1 Quake unit = 1 map unit = 1/13.2 stud.
]=]
ScaleConfig.QuakeUnitsPerStud = ScaleConfig.MapUnitsPerStud

-- Derived Roblox-facing values, computed once so nothing drifts.
ScaleConfig.Derived = {
	PlayerRunSpeedStudsPerSecond = ScaleConfig.PlayerRunSpeedMapUnitsPerTick
		* TICRATE
		* ScaleConfig.StudsPerMapUnit,
	PlayerWalkSpeedStudsPerSecond = ScaleConfig.PlayerWalkSpeedMapUnitsPerTick
		* TICRATE
		* ScaleConfig.StudsPerMapUnit,
	-- sv_maxspeed 320 Quake units/s in studs, now that a Quake unit is a map unit.
	QuakeSvMaxSpeedStudsPerSecond = 320 * ScaleConfig.StudsPerMapUnit,
	MissileRangeStuds = ScaleConfig.MissileRangeMapUnits * ScaleConfig.StudsPerMapUnit,
	-- 800 units/s^2 -> 60.606 studs/s^2, shared by both movement families.
	GravityStudsPerSecondSquared = ScaleConfig.GravityMapUnitsPerSecondSquared
		* ScaleConfig.StudsPerMapUnit,
	-- GoldSrc reference speeds converted for the parkour family.
	GoldSrcRunSpeedStudsPerSecond = 250 * ScaleConfig.StudsPerMapUnit,
	GoldSrcMaxSpeedStudsPerSecond = 320 * ScaleConfig.StudsPerMapUnit,
	GoldSrcJumpVelocityStudsPerSecond = 268.328157 * ScaleConfig.StudsPerMapUnit,
	GoldSrcStepHeightStuds = 18 * ScaleConfig.StudsPerMapUnit,
	MeleeRangeStuds = ScaleConfig.MeleeRangeMapUnits * ScaleConfig.StudsPerMapUnit,
	BarrelBlastRadiusStuds = ScaleConfig.BarrelBlastRadiusMapUnits * ScaleConfig.StudsPerMapUnit,
	-- Quake constants expressed in studs, at 1 unit = 1 map unit.
	-- 30 u/s -> 2.2727 studs/s.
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
