--!strict

--[=[
	Enemy table — the single source of truth for monster stats.

	All values are ORIGINAL DOOM values in DOOM units (map units, tics).
	`SpeedMapUnitsPerFrame` keeps the raw `speed` field from `info.c` because
	that is what the source actually stores; the per-second figure depends on how
	many tics each run frame lasts, which is recorded separately.

	Verification sources (linuxdoom-1.10, commit a77dfb96):
	  - `info.c`  — MT_POSSESSED, MT_SHOTGUY, MT_TROOP, MT_SERGEANT (pinky),
	                state durations for every run/attack/pain sequence,
	                projectile data (MT_TROOPSHOT, MT_TROCKET).
	  - `p_enemy.c` — A_PosAttack, A_SPosAttack, A_TroopAttack, A_SargAttack,
	                P_CheckMeleeRange, P_CheckMissileRange.
	  - `p_inter.c` — P_KillMobj drops and P_DamageMobj pain handling.

	Pain chance is stored exactly as `info.c` does: `PainChance / 256`.
	The classic "78.13%" numbers come from 200/256 = 78.125%, and DOOM compares
	`P_Random() < painchance`, so `PainChance` is a 0..255 threshold.
]=]

export type EnemyDrop = {
	ItemId: string,
	-- Amount in original units (bullets / shells) before difficulty doubling.
	Amount: number,
}

export type EnemyAttack =
	| {
		Kind: "Melee",
		DamageMultiplier: number,
		DamageSides: number,
	}
	| {
		Kind: "Hitscan",
		DamageMultiplier: number,
		DamageSides: number,
		Pellets: number,
		-- Horizontal spread in degrees from the source angle shift.
		SpreadDegrees: number,
		-- Random chance (0..1) that the monster chooses a ranged attack when in range.
		FireChance: number,
	}
	| {
		Kind: "Projectile",
		ProjectileId: string,
		DamageMultiplier: number,
		DamageSides: number,
		FireChance: number,
	}

export type EnemyDef = {
	Id: string,
	NameEn: string,
	NameRu: string,
	DoomThingId: number,
	-- Original `spawnhealth`.
	HitPoints: number,
	-- Original `speed` field, map units per *run frame*.
	SpeedMapUnitsPerFrame: number,
	-- Tics each run frame takes; speed per second = speed * 35 / RunFrameTics.
	RunFrameTics: number,
	RadiusMapUnits: number,
	HeightMapUnits: number,
	Mass: number,
	-- 0..255 threshold compared against P_Random() (see header).
	PainChance: number,
	-- Total tics of the pain animation (both pain states combined).
	PainTimeTics: number,
	-- Frames a monster stands still before its first attack after seeing you.
	ReactionTimeTics: number,
	-- Alert sound delay is handled by the AI; kept here as documentation.
	AlertSound: string,
	MeleeState: boolean,
	MissileState: boolean,
	-- Ordered attack list; the AI walks it in order, like A_Chase does.
	Attacks: { EnemyAttack },
	-- Drops resolved in P_KillMobj; amount is per pickup, before ITYTD doubling.
	Drops: { EnemyDrop },
	-- Monsters that are immune to own-species splash (not used by these four).
	ImplementedInMvp: boolean,
	Note: string?,
}

export type ProjectileDef = {
	Id: string,
	NameEn: string,
	SpeedMapUnitsPerSecond: number,
	DamageMultiplier: number,
	DamageSides: number,
	RadiusMapUnits: number,
	HeightMapUnits: number,
	-- Fireball explosions also apply blast damage? Imp fireball does not.
	BlastRadiusMapUnits: number?,
	BlastDamage: number?,
	-- Chance (0..1) that a fireball X-deaths a corpse on impact.
	ImplementedInMvp: boolean,
}

local Projectiles: { [string]: ProjectileDef } = {
	TroopShot = {
		Id = "TroopShot",
		NameEn = "Imp fireball",
		-- MT_TROOPSHOT speed = 10 map units/tic.
		SpeedMapUnitsPerSecond = 10 * 35,
		-- p_map.c: damage = (P_Random()%8+1) * info->damage, MT_TROOPSHOT damage = 3.
		DamageMultiplier = 3,
		DamageSides = 8,
		RadiusMapUnits = 6,
		HeightMapUnits = 8,
		ImplementedInMvp = true,
	},
}

local Enemies: { [string]: EnemyDef } = {
	Zombieman = {
		Id = "Zombieman",
		NameEn = "Zombieman",
		NameRu = "ЗОМБИ-ПЕХОТИНЕЦ",
		DoomThingId = 3004,
		HitPoints = 20,
		-- MT_POSSESSED speed 8, run frames S_POSS_RUN1..8 last 4 tics each.
		SpeedMapUnitsPerFrame = 8,
		RunFrameTics = 4,
		RadiusMapUnits = 20,
		HeightMapUnits = 56,
		Mass = 100,
		PainChance = 200,
		PainTimeTics = 6,
		ReactionTimeTics = 8,
		AlertSound = "DSPOSIT1-3",
		MeleeState = false,
		MissileState = true,
		Attacks = {
			{
				Kind = "Hitscan",
				DamageMultiplier = 3,
				DamageSides = 5,
				Pellets = 1,
				-- A_PosAttack uses (P_Random()-P_Random())<<20 => 22.34 deg.
				SpreadDegrees = 22.34,
				FireChance = 1,
			},
		},
		Drops = { { ItemId = "Clip", Amount = 5 } },
		ImplementedInMvp = true,
		Note = "Aims for 10 tics then fires one pellet; wide spread misses at range.",
	},

	ShotgunGuy = {
		Id = "ShotgunGuy",
		NameEn = "Shotgun Guy",
		NameRu = "СЕРЖАНТ",
		DoomThingId = 9,
		HitPoints = 30,
		-- MT_SHOTGUY speed 8, run frames last 3 tics each.
		SpeedMapUnitsPerFrame = 8,
		RunFrameTics = 3,
		RadiusMapUnits = 20,
		HeightMapUnits = 56,
		Mass = 100,
		PainChance = 170,
		PainTimeTics = 6,
		ReactionTimeTics = 8,
		AlertSound = "DSPOSIT1-3",
		MeleeState = false,
		MissileState = true,
		Attacks = {
			{
				Kind = "Hitscan",
				DamageMultiplier = 3,
				DamageSides = 5,
				Pellets = 3,
				SpreadDegrees = 22.34,
				FireChance = 1,
			},
		},
		Drops = { { ItemId = "Shotgun", Amount = 4 } },
		ImplementedInMvp = true,
		Note = "3 pellets x 3-15 damage. Drops a shotgun with 4 shells.",
	},

	Imp = {
		Id = "Imp",
		NameEn = "Imp",
		NameRu = "ИМП",
		DoomThingId = 3001,
		HitPoints = 60,
		-- MT_TROOP speed 8, run frames last 3 tics each.
		SpeedMapUnitsPerFrame = 8,
		RunFrameTics = 3,
		RadiusMapUnits = 20,
		HeightMapUnits = 56,
		Mass = 100,
		PainChance = 200,
		PainTimeTics = 4,
		ReactionTimeTics = 8,
		AlertSound = "DSBGSIT1",
		MeleeState = true,
		MissileState = true,
		Attacks = {
			-- A_TroopAttack tries melee first, then the fireball.
			{
				Kind = "Melee",
				DamageMultiplier = 3,
				DamageSides = 8,
			},
			{
				Kind = "Projectile",
				ProjectileId = "TroopShot",
				DamageMultiplier = 3,
				DamageSides = 8,
				FireChance = 1,
			},
		},
		Drops = {},
		ImplementedInMvp = true,
		Note = "Claws when adjacent, otherwise lobs a 10 map-units/tic fireball.",
	},

	Demon = {
		Id = "Demon",
		NameEn = "Demon (Pinky)",
		NameRu = "ДЕМОН",
		DoomThingId = 3002,
		HitPoints = 150,
		-- MT_SERGEANT (pinky) speed 10, run frames last 2 tics each.
		SpeedMapUnitsPerFrame = 10,
		RunFrameTics = 2,
		RadiusMapUnits = 30,
		HeightMapUnits = 56,
		Mass = 400,
		PainChance = 180,
		PainTimeTics = 4,
		ReactionTimeTics = 8,
		AlertSound = "DSSGTSIT",
		MeleeState = true,
		MissileState = false,
		Attacks = {
			{
				Kind = "Melee",
				DamageMultiplier = 4,
				DamageSides = 10,
			},
		},
		Drops = {},
		ImplementedInMvp = true,
		Note = "Fastest of the four, melee only. Zig-zags while chasing.",
	},
}

local EnemyData = {
	Enemies = Enemies,
	Projectiles = Projectiles,

	-- Deterministic order for ARMS-style kill counters and tests.
	Order = { "Zombieman", "ShotgunGuy", "Imp", "Demon" } :: { string },

	-- Alert is only triggered by sight or by any shot fired nearby.
	AlertReactionTics = 8,

	-- Monsters gib when health drops below -spawnhealth (P_KillMobj).
	GibHealthFraction = 1,

	-- Nightmare respawn: 12 seconds minimum, then a 1/8 chance per 32-tick check.
	NightmareRespawnMinSeconds = 12,
	NightmareRespawnCheckTics = 32,
}

--[=[
	Speed in map units per second, matching the per-second figures on the wiki,
	derived from the run frame duration instead of being copied.
]=]
function EnemyData.speedMapUnitsPerSecond(enemy: EnemyDef): number
	return enemy.SpeedMapUnitsPerFrame * 35 / enemy.RunFrameTics
end

function EnemyData.painChanceFraction(enemy: EnemyDef): number
	return enemy.PainChance / 256
end

function EnemyData.damageRange(multiplier: number, sides: number): (number, number)
	return multiplier, multiplier * sides
end

-- Time the pain animation keeps a monster out of its attack, in seconds.
function EnemyData.painTimeSeconds(enemy: EnemyDef): number
	return enemy.PainTimeTics / 35
end

function EnemyData.get(enemyId: string): EnemyDef?
	return Enemies[enemyId]
end

function EnemyData.getProjectile(projectileId: string): ProjectileDef?
	return Projectiles[projectileId]
end

return table.freeze(EnemyData)
