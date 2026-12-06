--!strict

--[=[
	Weapon table — the single source of truth for weapon behaviour.

	Every number here is an ORIGINAL DOOM value expressed in DOOM units
	(map units, tics, "damage rolls"). Nothing in this file is converted to
	Roblox studs/seconds: conversion happens in ScaleConfig at the point of use.
	This keeps the classic values verifiable against the source.

	Verification sources (linuxdoom-1.10, commit a77dfb96):
	  - `p_pspr.c` — A_Punch, A_Saw, P_GunShot, A_FireShotgun, A_FireShotgun2,
	    A_FireCGun, A_FireMissile, A_FirePlasma, A_FireBFG.
	  - `info.c`    — state durations (S_PISTOL1..4, S_SGUN1..9, S_DSGUN1..10, ...).
	  - `d_items.c` — weaponinfo ammo types.
	  - `p_inter.c` — clipammo/maxammo and P_GiveWeapon ammo grants.

	Damage model
	------------
	Classic DOOM rolls damage as `Multiplier * (P_Random() % Sides + 1)`, where
	P_Random() returns 0..255. `DamageRoll` stores {Multiplier, Sides} so the
	range (Multiplier .. Multiplier*Sides) can be derived instead of duplicated.

	Rate of fire model
	------------------
	Actions run when a psprite state is ENTERED, and A_ReFire chains straight
	into the next attack state and skips its own state duration. Therefore one
	full "held trigger" cycle is the sum of state durations from the attack
	state until it is reached again, EXCLUDING the A_ReFire state's tics.

	  Fist        : PUNCH2 4 + PUNCH3 5 + PUNCH4 4 + PUNCH1 4               = 17 tics
	  Chainsaw    : SAW1 4 + SAW2 4                                          =  8 tics (2 hits)
	  Pistol      : PISTOL2 6 + PISTOL3 4 + PISTOL1 4                        = 14 tics
	  Shotgun     : 7+5+5+4+5+5+3+3                                          = 37 tics
	  SuperShotgun: 3+7+7+7+7+7+7+6+6                                        = 57 tics
	  Chaingun    : CHAIN1 4 + CHAIN2 4                                       =  8 tics (2 shots)
	  Rocket      : MISSILE1 8 + MISSILE2 12 (no auto-refire)                = 20 tics
	  Plasma      : PLASMA1 3 (A_ReFire chains immediately)                  =  3 tics
	  BFG         : BFG1 20 + BFG2 10 + BFG3 10 (no auto-refire)             = 40 tics

	Note: the super shotgun's 57-tics cycle includes the 3-tic `DSGUN1` re-ready
	frame. Some community tables quote 51 tics / 41 rounds per minute by skipping
	that frame; 57 tics / 36.8 rpm is what actually limits sustained fire.

	MVP scope decision (spec 5.1, "Решение по объёму")
	-------------------------------------------------
	`ImplementedInMvp = false` marks weapons that are only data for now.
	The MVP ships slots 1–3 (fist, chainsaw, pistol, shotgun, super shotgun).
	Slots 4–7 (chaingun, rocket launcher, plasma rifle, BFG9000) are complete
	data tables but render as locked entries in ARMS until a later step.
	Because MAP01's rocket-launcher secret arrives with MAP01 (step 6), no
	secret can exist without its weapon.
]=]

export type AmmoType = "None" | "Bullets" | "Shells" | "Rockets" | "Cells"

export type DamageRoll = {
	Multiplier: number,
	Sides: number,
}

export type HitscanAttack = {
	Kind: "Hitscan",
	Damage: DamageRoll,
	Pellets: number,
	RangeMapUnits: number,
	-- Horizontal spread in degrees, derived from the source angle shift.
	SpreadDegrees: number,
	-- Vertical spread in degrees (only the super shotgun randomises pitch).
	VerticalSpreadDegrees: number,
	-- The first shot of a burst is perfectly accurate (A_FirePistol/A_FireCGun).
	FirstShotAccurate: boolean,
}

export type ProjectileAttack = {
	Kind: "Projectile",
	Damage: DamageRoll,
	SpeedMapUnitsPerSecond: number,
	-- Additional blast damage, applies to rockets (A_Explode, radius 128).
	BlastRadiusMapUnits: number?,
	BlastDamage: number?,
	-- BFG tracers only: how many rays are cast, in which cone and at what damage.
	TracerCount: number?,
	TracerDamage: DamageRoll?,
	TracerRangeMapUnits: number?,
	TracerConeDegrees: number?,
}

export type MeleeAttack = {
	Kind: "Melee",
	Damage: DamageRoll,
	RangeMapUnits: number,
	-- Chainsaw never pushes the target (P_DamageMobj skips thrust for it).
	AppliesThrust: boolean,
	-- Chainsaw pulls the view onto the target by ANG90/20 (~4.5 degrees) per hit.
	AimAssistStepDegrees: number,
}

export type AttackSpec = HitscanAttack | ProjectileAttack | MeleeAttack

export type WeaponDef = {
	Id: string,
	Slot: number,
	NameEn: string,
	NameRu: string,
	AmmoType: AmmoType,
	AmmoPerShot: number,
	-- Tics for one full held-trigger cycle (see the rate-of-fire derivation).
	TicsPerAttackCycle: number,
	-- Shots fired inside one cycle (chaingun and chainsaw fire twice per cycle).
	ShotsPerCycle: number,
	Attack: AttackSpec,
	-- Ammo granted by walking over the weapon: "clips" of clipammo[ammoType].
	PickupClipsPlaced: number,
	PickupClipsDropped: number,
	ImplementedInMvp: boolean,
	Note: string?,
}

--[=[
	clipammo[] from p_inter.c: {clip 10, shell 4, cell 20, rocket 1}.
	Order in the original is am_clip, am_shell, am_cell, am_misl.
]=]
local AMMO_CLIP_UNITS: { [AmmoType]: number } = {
	None = 0,
	Bullets = 10,
	Shells = 4,
	Cells = 20,
	Rockets = 1,
}

--[=[
	maxammo[] from p_inter.c: bullets 200, shells 50, cells 300, rockets 50.
	A backpack doubles every entry (P_TouchSpecialThing, SPR_BPAK).
]=]
local BASE_MAX_AMMO: { [AmmoType]: number } = {
	None = 0,
	Bullets = 200,
	Shells = 50,
	Cells = 300,
	Rockets = 50,
}

-- Degrees of maximum horizontal spread from `(P_Random()-P_Random())<<18`.
-- 255 * 2^18 / 2^32 * 360 = 5.586 degrees.
local GUNSHOT_SPREAD_DEG = 5.586
-- Super shotgun uses <<19 for yaw (11.17 deg) and <<5 for slope (7.12 deg).
local SUPERSHOTGUN_SPREAD_DEG = 11.17
local SUPERSHOTGUN_VERTICAL_SPREAD_DEG = 7.12
-- Monster hitscan uses <<20 (22.34 deg).
local MONSTER_GUNSHOT_SPREAD_DEG = 22.34
-- Fist/chainsaw use <<18 for yaw as well.
local MELEE_SPREAD_DEG = 5.586

local MISSILERANGE = 32 * 64
local MELEERANGE = 64

local Weapons: { [string]: WeaponDef } = {
	Fist = {
		Id = "Fist",
		Slot = 1,
		NameEn = "Fist",
		NameRu = "КУЛАК",
		AmmoType = "None",
		AmmoPerShot = 0,
		TicsPerAttackCycle = 17,
		ShotsPerCycle = 1,
		Attack = {
			Kind = "Melee",
			Damage = { Multiplier = 2, Sides = 10 },
			RangeMapUnits = MELEERANGE,
			AppliesThrust = true,
			AimAssistStepDegrees = 0,
		},
		PickupClipsPlaced = 0,
		PickupClipsDropped = 0,
		ImplementedInMvp = true,
		Note = "Starting weapon. Berserk multiplies damage by 10 (A_Punch).",
	},

	Chainsaw = {
		Id = "Chainsaw",
		Slot = 1,
		NameEn = "Chainsaw",
		NameRu = "БЕНЗОПИЛА",
		AmmoType = "None",
		AmmoPerShot = 0,
		TicsPerAttackCycle = 8,
		ShotsPerCycle = 2,
		Attack = {
			Kind = "Melee",
			Damage = { Multiplier = 2, Sides = 10 },
			RangeMapUnits = MELEERANGE + 1,
			AppliesThrust = false,
			AimAssistStepDegrees = 90 / 20,
		},
		PickupClipsPlaced = 0,
		PickupClipsDropped = 0,
		ImplementedInMvp = true,
		Note = "525 hits/min (4 tics per hit). Never causes thrust; snaps aim onto the target.",
	},

	Pistol = {
		Id = "Pistol",
		Slot = 2,
		NameEn = "Pistol",
		NameRu = "ПИСТОЛЕТ",
		AmmoType = "Bullets",
		AmmoPerShot = 1,
		TicsPerAttackCycle = 14,
		ShotsPerCycle = 1,
		Attack = {
			Kind = "Hitscan",
			Damage = { Multiplier = 5, Sides = 3 },
			Pellets = 1,
			RangeMapUnits = MISSILERANGE,
			SpreadDegrees = GUNSHOT_SPREAD_DEG,
			VerticalSpreadDegrees = 0,
			FirstShotAccurate = true,
		},
		PickupClipsPlaced = 0,
		PickupClipsDropped = 0,
		ImplementedInMvp = true,
		Note = "150 rpm. First shot of a burst is exact, held fire spreads.",
	},

	Shotgun = {
		Id = "Shotgun",
		Slot = 3,
		NameEn = "Shotgun",
		NameRu = "ДРОБОВИК",
		AmmoType = "Shells",
		AmmoPerShot = 1,
		TicsPerAttackCycle = 37,
		ShotsPerCycle = 1,
		Attack = {
			Kind = "Hitscan",
			Damage = { Multiplier = 5, Sides = 3 },
			Pellets = 7,
			RangeMapUnits = MISSILERANGE,
			SpreadDegrees = GUNSHOT_SPREAD_DEG,
			VerticalSpreadDegrees = 0,
			FirstShotAccurate = false,
		},
		PickupClipsPlaced = 2,
		PickupClipsDropped = 1,
		ImplementedInMvp = true,
		Note = "7 pellets, horizontal-only spread. Pump action between shots.",
	},

	SuperShotgun = {
		Id = "SuperShotgun",
		Slot = 3,
		NameEn = "Super Shotgun",
		NameRu = "СУПЕРДРОБОВИК",
		AmmoType = "Shells",
		AmmoPerShot = 2,
		TicsPerAttackCycle = 57,
		ShotsPerCycle = 1,
		Attack = {
			Kind = "Hitscan",
			Damage = { Multiplier = 5, Sides = 3 },
			Pellets = 20,
			RangeMapUnits = MISSILERANGE,
			SpreadDegrees = SUPERSHOTGUN_SPREAD_DEG,
			VerticalSpreadDegrees = SUPERSHOTGUN_VERTICAL_SPREAD_DEG,
			FirstShotAccurate = false,
		},
		PickupClipsPlaced = 2,
		PickupClipsDropped = 1,
		ImplementedInMvp = true,
		Note = "Uses 2 shells. ARMS does not light slot 3 if only the SSG is owned.",
	},

	Chaingun = {
		Id = "Chaingun",
		Slot = 4,
		NameEn = "Chaingun",
		NameRu = "ПУЛЕМЁТ",
		AmmoType = "Bullets",
		AmmoPerShot = 1,
		TicsPerAttackCycle = 8,
		ShotsPerCycle = 2,
		Attack = {
			Kind = "Hitscan",
			Damage = { Multiplier = 5, Sides = 3 },
			Pellets = 1,
			RangeMapUnits = MISSILERANGE,
			SpreadDegrees = GUNSHOT_SPREAD_DEG,
			VerticalSpreadDegrees = 0,
			FirstShotAccurate = true,
		},
		PickupClipsPlaced = 2,
		PickupClipsDropped = 1,
		ImplementedInMvp = false,
		Note = "Fires in pairs: 2 shots per 8 tics = 525 rpm.",
	},

	RocketLauncher = {
		Id = "RocketLauncher",
		Slot = 5,
		NameEn = "Rocket Launcher",
		NameRu = "РАКЕТОМЁТ",
		AmmoType = "Rockets",
		AmmoPerShot = 1,
		TicsPerAttackCycle = 20,
		ShotsPerCycle = 1,
		Attack = {
			Kind = "Projectile",
			Damage = { Multiplier = 20, Sides = 8 },
			SpeedMapUnitsPerSecond = 20 * 35,
			BlastRadiusMapUnits = 128,
			BlastDamage = 128,
		},
		PickupClipsPlaced = 2,
		PickupClipsDropped = 1,
		ImplementedInMvp = false,
		Note = "Direct hit 20-160 plus 128-radius blast. MAP01 secret weapon.",
	},

	PlasmaRifle = {
		Id = "PlasmaRifle",
		Slot = 6,
		NameEn = "Plasma Rifle",
		NameRu = "ПЛАЗМА",
		AmmoType = "Cells",
		AmmoPerShot = 1,
		TicsPerAttackCycle = 3,
		ShotsPerCycle = 1,
		Attack = {
			Kind = "Projectile",
			Damage = { Multiplier = 5, Sides = 8 },
			SpeedMapUnitsPerSecond = 25 * 35,
		},
		PickupClipsPlaced = 2,
		PickupClipsDropped = 1,
		ImplementedInMvp = false,
		Note = "700 rpm, 5-40 per shot.",
	},

	BFG9000 = {
		Id = "BFG9000",
		Slot = 7,
		NameEn = "BFG9000",
		NameRu = "BFG9000",
		AmmoType = "Cells",
		AmmoPerShot = 40,
		TicsPerAttackCycle = 40,
		ShotsPerCycle = 1,
		Attack = {
			Kind = "Projectile",
			-- MT_BFG has damage = 100, so a direct hit rolls 100..800.
			Damage = { Multiplier = 100, Sides = 8 },
			SpeedMapUnitsPerSecond = 25 * 35,
			-- Vanilla BFG does NOT call A_Explode on landing (S_BFGLAND has no
			-- A_Explode state); its area damage comes only from A_BFGSpray.
			TracerCount = 40,
			TracerDamage = { Multiplier = 15, Sides = 8 },
			TracerRangeMapUnits = 16 * 64,
			TracerConeDegrees = 90,
		},
		PickupClipsPlaced = 2,
		PickupClipsDropped = 1,
		ImplementedInMvp = false,
		Note = "40 cells per shot. A_BFGSpray traces 40 rays inside a 90 degree cone.",
	},
}

-- Deterministic slot order used by ARMS, number keys, and weapon cycling.
local SLOT_ORDER: { string } = {
	"Fist",
	"Chainsaw",
	"Pistol",
	"Shotgun",
	"SuperShotgun",
	"Chaingun",
	"RocketLauncher",
	"PlasmaRifle",
	"BFG9000",
}

local WeaponData = {
	Weapons = Weapons,

	-- Slot -> weapon ids that live on it (slot 1 = fist/chainsaw, slot 3 = SG/SSG).
	SlotOrder = SLOT_ORDER,

	-- Ammunition order used by the status bar (BULL, SHEL, ROKT, CELL).
	StatusBarAmmoOrder = { "Bullets", "Shells", "Rockets", "Cells" } :: { AmmoType },

	AmmoClipUnits = AMMO_CLIP_UNITS,
	BaseMaxAmmo = BASE_MAX_AMMO,

	-- Backpack doubles every ammo cap (p_inter.c, SPR_BPAK).
	BackpackMaxAmmo = {
		None = 0,
		Bullets = BASE_MAX_AMMO.Bullets * 2,
		Shells = BASE_MAX_AMMO.Shells * 2,
		Rockets = BASE_MAX_AMMO.Rockets * 2,
		Cells = BASE_MAX_AMMO.Cells * 2,
	} :: { [AmmoType]: number },

	SpreadDegrees = {
		Gunshot = GUNSHOT_SPREAD_DEG,
		SuperShotgun = SUPERSHOTGUN_SPREAD_DEG,
		SuperShotgunVertical = SUPERSHOTGUN_VERTICAL_SPREAD_DEG,
		MonsterGunshot = MONSTER_GUNSHOT_SPREAD_DEG,
		Melee = MELEE_SPREAD_DEG,
	},

	-- Hard range limits used by hit registration, in map units.
	Ranges = {
		Missile = MISSILERANGE,
		Melee = MELEERANGE,
	},

	-- Weapon switching order used when the current weapon runs dry.
	-- Mirrors P_CheckAmmo in p_pspr.c (inventory order when firing stops).
	DryFireFallbackOrder = {
		"PlasmaRifle",
		"SuperShotgun",
		"Chaingun",
		"Shotgun",
		"Pistol",
		"Chainsaw",
		"RocketLauncher",
		"BFG9000",
		"Fist",
	},
}

--[=[
	Minimum / maximum damage produced by a roll, ignoring pellet count.
	The original never rolls below Multiplier (P_Random()%Sides can be 0).
]=]
function WeaponData.damageRange(roll: DamageRoll): (number, number)
	return roll.Multiplier, roll.Multiplier * roll.Sides
end

--[=[
	Sustained rounds (or pellets, for the melee weapons) per minute, derived
	from the state durations rather than copied from a wiki table.
]=]
function WeaponData.roundsPerMinute(weapon: WeaponDef): number
	return weapon.ShotsPerCycle * weapon.TicsPerAttackCycle ^ -1 * 35 * 60
end

function WeaponData.attackCycleSeconds(weapon: WeaponDef): number
	return weapon.TicsPerAttackCycle / 35
end

--[=[
	Total pellets/fragments of one trigger pull, used by tests and by the
	server hit registration to know how many rays to cast.
]=]
function WeaponData.pelletsPerShot(weapon: WeaponDef): number
	if weapon.Attack.Kind == "Hitscan" then
		return weapon.Attack.Pellets
	end
	return 1
end

--[=[
	Ammo granted by a placed or dropped weapon pickup, in units of the ammo type.
	`P_GiveWeapon` gives 2 clips for a placed weapon and 1 for a dropped one,
	then `P_GiveAmmo` doubles that on ITYTD and Nightmare.
]=]
function WeaponData.pickupAmmo(weapon: WeaponDef, dropped: boolean, doubleAmmo: boolean): number
	local clips = if dropped then weapon.PickupClipsDropped else weapon.PickupClipsPlaced
	local amount = clips * AMMO_CLIP_UNITS[weapon.AmmoType]
	if doubleAmmo then
		amount *= 2
	end
	return amount
end

-- Slot 3 lights up only when the plain shotgun is owned (DOOM II ARMS quirk).
function WeaponData.isImplementedInMvp(weaponId: string): boolean
	local weapon = Weapons[weaponId]
	return weapon ~= nil and weapon.ImplementedInMvp
end

function WeaponData.get(weaponId: string): WeaponDef?
	return Weapons[weaponId]
end

return table.freeze(WeaponData)
