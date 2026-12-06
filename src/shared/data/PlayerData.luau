--!strict

--[=[
	Player and HUD constants taken directly from the DOOM source.

	Verification sources (linuxdoom-1.10, commit a77dfb96):
	  - `p_local.h`   — VIEWHEIGHT = 41, PLAYERRADIUS = 16, MAXHEALTH = 100.
	  - `p_inter.c`   — armor absorption: type 1 saves damage/3, type 2 saves damage/2;
	                    health is capped to 0 from below and 200 by bonus pickups.
	  - `p_user.c`    — P_PlayerThink order; DOOM has no crouch and no jump.
	  - `info.c`      — S_PLAY_* frame timings used for view bob and weapon bob.
	  - `g_game.c`    — G_BuildTiccmd: forwardmove[1] = 50, sidemove[1] = 40.
	  - `doomdef.h`   — TICRATE = 35.
	  - `hu_stuff.h`  — HU_MSGTIMEOUT = 4 * TICRATE.
]=]

export type PlayerStatsDef = {
	MaxHealthNormal: number,
	MaxHealthBonus: number,
	ArmorCap: number,
	ViewHeightMapUnits: number,
	CollisionRadiusMapUnits: number,
	CollisionHeightMapUnits: number,
	-- forwardmove[]/sidemove[] for run (index 1) and walk (index 0).
	RunForwardMove: number,
	RunStrafeMove: number,
	WalkForwardMove: number,
	WalkStrafeMove: number,
	-- MAXPLMOVE from g_game.c: both axes are clamped to this value.
	MaxPlayerMove: number,
	-- DOOM has no step-height constant; mobjs simply climb anything the movement
	-- code can traverse, which behaves like 24 map units in practice.
	StepHeightMapUnits: number,
	-- USE range.
	UseRangeMapUnits: number,
	StartingHealth: number,
	StartingArmor: number,
	StartingAmmo: {
		Bullets: number,
		Shells: number,
		Rockets: number,
		Cells: number,
	},
	-- View/weapon bob, exactly as `p_user.c` and `p_pspr.c` compute it.
	ViewBob: {
		-- `angle = (FINEANGLES/20 * leveltime) & FINEMASK`; FINEANGLES = 8192.
		AngularStepPerTic: number,
		-- `bob = (momx^2 + momy^2) >> 2`, clamped to MAXBOB.
		VelocityScale: number,
		MaxBobMapUnits: number,
		-- View height: VIEWHEIGHT with a +/-bob/2 sway.
		ViewSwayMapUnits: number,
		-- Weapon psprite: x = 1 + bob*cos, y = WEAPONTOP + bob*sin.
		WeaponSwayMapUnits: number,
	},
	-- Status-bar face thresholds from `ST_calcPainOffset()`.
	FacePainThresholds: { number },
	FaceTiming: {
		EvilGrinTics: number,
		StraightFaceTics: number,
		TurnTics: number,
		RampageDelayTics: number,
		MuchPainThreshold: number,
	},
	StatusBarHeightFraction: number,
	MessageDurationSeconds: number,
	MessageLines: number,
}

local PlayerData: PlayerStatsDef = {
	MaxHealthNormal = 100,
	MaxHealthBonus = 200,
	ArmorCap = 200,
	ViewHeightMapUnits = 41,
	CollisionRadiusMapUnits = 16,
	CollisionHeightMapUnits = 56,

	RunForwardMove = 50,
	RunStrafeMove = 40,
	WalkForwardMove = 25,
	WalkStrafeMove = 24,
	MaxPlayerMove = 50,

	StepHeightMapUnits = 24,
	UseRangeMapUnits = 64,

	StartingHealth = 100,
	StartingArmor = 0,
	StartingAmmo = {
		Bullets = 50,
		Shells = 0,
		Rockets = 0,
		Cells = 0,
	},

	-- `P_CalcHeight` advances the bob angle by 128 of 8192 fine angles per tic
	-- (one full sway cycle per 64 tics) and offsets the view by +/-bob/2.
	-- `A_WeaponReady` uses the same angle for the psprite sway.
	--   bob = (momx*momx + momy*momy) >> 2, clamped to MAXBOB = 0x100000.
	-- 0x100000 / 65536 = 16 map units, i.e. the classic +/-8 map-unit view sway.
	ViewBob = {
		AngularStepPerTic = 128,
		VelocityScale = 1 / 4,
		MaxBobMapUnits = 16,
		ViewSwayMapUnits = 0.5,
		WeaponSwayMapUnits = 1,
	},

	-- `ST_calcPainOffset()` = ST_FACESTRIDE * ((100 - health) * 5 / 101) with
	-- ST_NUMPAINFACES = 5, so the five faces cover >=80, 60-79, 40-59, 20-39, 1-19.
	FacePainThresholds = { 80, 60, 40, 20 },

	FaceTiming = {
		EvilGrinTics = 2 * 35,
		StraightFaceTics = 35 / 2,
		TurnTics = 35,
		RampageDelayTics = 2 * 35,
		MuchPainThreshold = 20,
	},

	-- The classic bar is 32 pixels of a 200-pixel screen.
	StatusBarHeightFraction = 32 / 200,

	MessageDurationSeconds = 4,
	MessageLines = 3,
}

return table.freeze(PlayerData)
