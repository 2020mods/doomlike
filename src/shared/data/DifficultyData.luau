--!strict

--[=[
	Difficulty (skill) table with real gameplay effects, not just names.

	Verification sources (linuxdoom-1.10, commit a77dfb96):
	  - `doomdef.h` — skill_t order: sk_baby, sk_easy, sk_medium, sk_hard, sk_nightmare.
	  - `p_mobj.c`  — P_SpawnMapThing picks the spawn bit:
	        sk_baby -> 1, sk_easy -> 1, sk_medium -> 2, sk_hard -> 4, sk_nightmare -> 4.
	    So there are exactly THREE spawn sets: light (1), medium (2), hard (4).
	  - `p_inter.c` — P_DamageMobj: `if (player && gameskill == sk_baby) damage >>= 1`.
	  - `p_inter.c` — P_GiveAmmo: ITYTD and Nightmare double every ammo grant.
	  - `g_game.c`  — G_InitNew: Nightmare halves the S_SARG_RUN1..S_SARG_PAIN2
	    state durations, doubles MT_TROOPSHOT/MT_HEADSHOT/MT_BRUISERSHOT speed,
	    and sets `respawnmonsters = true`.
	  - `p_mobj.c`  — P_NightmareRespawn: 12 seconds (12*35 tics) minimum, then a
	    1/8 chance every 32 tics (P_Random() > 4 rejects).

	Vanilla DOOM does not block saving on Nightmare (G_DoSaveGame has no skill
	check), so this project keeps saves enabled on every difficulty; only debug
	cheats stay disabled, which is a project decision documented here.
]=]

export type SpawnSet = "Light" | "Medium" | "Hard"

export type DifficultyDef = {
	Id: string,
	Number: number,
	NameEn: string,
	NameRu: string,
	-- Short UI description of what changes.
	EffectRu: string,
	SpawnSet: SpawnSet,
	-- Ammo pickups are doubled (ITYTD and Nightmare).
	DoubleAmmo: boolean,
	-- Incoming player damage is halved (ITYTD only).
	HalfPlayerDamage: boolean,
	-- Monsters move/attack faster and projectiles fly faster (Nightmare).
	FastMonsters: boolean,
	-- Monsters respawn 12 seconds after dying (Nightmare).
	RespawnMonsters: boolean,
	-- Monsters attack the moment they see the player (Nightmare).
	InstantAttackOnSight: boolean,
	-- Saving is allowed; kept explicit so a future port can flip it.
	SavingAllowed: boolean,
	CheatsAllowed: boolean,
}

local Difficulties: { DifficultyDef } = {
	{
		Id = "ImTooYoungToDie",
		Number = 1,
		NameEn = "I'm Too Young To Die",
		NameRu = "МНЕ РАНО УМИРАТЬ",
		EffectRu = "Лёгкий набор монстров, двойной боезапас, половина урона",
		SpawnSet = "Light",
		DoubleAmmo = true,
		HalfPlayerDamage = true,
		FastMonsters = false,
		RespawnMonsters = false,
		InstantAttackOnSight = false,
		SavingAllowed = true,
		CheatsAllowed = false,
	},
	{
		Id = "HeyNotTooRough",
		Number = 2,
		NameEn = "Hey, Not Too Rough",
		NameRu = "ЭЙ, НЕ СЛИШКОМ ГРУБО",
		EffectRu = "Лёгкий набор монстров, обычный боезапас и урон",
		SpawnSet = "Light",
		DoubleAmmo = false,
		HalfPlayerDamage = false,
		FastMonsters = false,
		RespawnMonsters = false,
		InstantAttackOnSight = false,
		SavingAllowed = true,
		CheatsAllowed = false,
	},
	{
		Id = "HurtMePlenty",
		Number = 3,
		NameEn = "Hurt Me Plenty",
		NameRu = "СДЕЛАЙ МНЕ БОЛЬНО",
		EffectRu = "Стандартный набор монстров (по умолчанию)",
		SpawnSet = "Medium",
		DoubleAmmo = false,
		HalfPlayerDamage = false,
		FastMonsters = false,
		RespawnMonsters = false,
		InstantAttackOnSight = false,
		SavingAllowed = true,
		CheatsAllowed = false,
	},
	{
		Id = "UltraViolence",
		Number = 4,
		NameEn = "Ultra-Violence",
		NameRu = "УЛЬТРАНАСИЛИЕ",
		EffectRu = "Максимальный набор монстров",
		SpawnSet = "Hard",
		DoubleAmmo = false,
		HalfPlayerDamage = false,
		FastMonsters = false,
		RespawnMonsters = false,
		InstantAttackOnSight = false,
		SavingAllowed = true,
		CheatsAllowed = false,
	},
	{
		Id = "Nightmare",
		Number = 5,
		NameEn = "Nightmare!",
		NameRu = "КОШМАР!",
		EffectRu = "Максимум монстров, двойной боезапас, быстрые и респавнящиеся монстры",
		SpawnSet = "Hard",
		DoubleAmmo = true,
		HalfPlayerDamage = false,
		FastMonsters = true,
		RespawnMonsters = true,
		InstantAttackOnSight = true,
		SavingAllowed = true,
		CheatsAllowed = false,
	},
}

local SPAWN_BITS: { [SpawnSet]: number } = {
	Light = 1,
	Medium = 2,
	Hard = 4,
}

local DifficultyData = {
	Difficulties = Difficulties,
	DefaultIndex = 3,

	-- Map-thing spawn bits, mirrored from P_SpawnMapThing.
	SpawnBits = SPAWN_BITS,

	-- Nightmare respawn timing (P_NightmareRespawn).
	RespawnMinTics = 12 * 35,
	RespawnCheckTics = 32,
	-- P_Random() > 4 rejects, so 5 of 256 outcomes pass per check.
	RespawnChancePerCheck = (256 - 4) / 256,
}

function DifficultyData.get(index: number): DifficultyDef
	if index < 1 or index > #Difficulties then
		return Difficulties[DifficultyData.DefaultIndex]
	end
	return Difficulties[index]
end

function DifficultyData.getById(id: string): DifficultyDef?
	for _, difficulty in Difficulties do
		if difficulty.Id == id then
			return difficulty
		end
	end
	return nil
end

--[=[
	Whether a spawn declared for `spawnSet` should exist on this difficulty.
	This is the runtime equivalent of `mthing->options & bit`.

	Level data may repeat one actor in several sets to reproduce DOOM map things
	whose skill flags OR several bits together (e.g. HMP + UV).
]=]
function DifficultyData.shouldSpawn(spawnSet: SpawnSet, difficulty: DifficultyDef): boolean
	return SPAWN_BITS[spawnSet] == SPAWN_BITS[difficulty.SpawnSet]
end

--[=[
	Applies the difficulty modifier to player damage, mirroring
	`if (player && gameskill == sk_baby) damage >>= 1;`
	wrapped in a single helper so every damage path uses it.
]=]
function DifficultyData.modifyPlayerDamage(damage: number, difficulty: DifficultyDef): number
	if difficulty.HalfPlayerDamage then
		return math.floor(damage / 2)
	end
	return damage
end

--[=[
	Applies the difficulty multiplier to an ammo grant
	(P_GiveAmmo doubles on ITYTD and Nightmare).
]=]
function DifficultyData.modifyAmmoGrant(amount: number, difficulty: DifficultyDef): number
	if difficulty.DoubleAmmo then
		return amount * 2
	end
	return amount
end

--[=[
	Effective monster run-frame duration in tics after fast-monster processing.
	Nightmare halves every S_SARG_RUN1..S_SARG_PAIN2 duration.
]=]
function DifficultyData.modifyMonsterTics(tics: number, difficulty: DifficultyDef): number
	if difficulty.FastMonsters then
		return math.max(1, math.floor(tics / 2))
	end
	return tics
end

return table.freeze(DifficultyData)
