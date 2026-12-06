--!strict

--[=[
	MAP01 "Entryway" — data only.

	Scope note (step 6 of the plan): this file currently carries the metadata,
	title, par time, starting loadout, texture sets, the five secret definitions,
	and an empty spawn list. Geometry and the full monster/item layout are built
	in step 6 together with `LevelBuilder`, so every secret below lands with the
	weapon and pickups it actually contains (in particular the rocket launcher in
	secret 4, which is why the rocket launcher is in scope at all).

	Verified references:
	  - DOOM II `cpars[]` in `g_game.c`: map 1 = 30 seconds.
	  - Five secrets as documented on the Doom Wiki (Entryway) and re-stated in
	    the specification, section 8.2.
	  - Starting loadout: pistol + 50 bullets, 100% health, no armor (section 8.2).
]=]

export type SecretDef = {
	Id: string,
	NameRu: string,
	-- What the player finds inside; used by tests and the intermission counter.
	Rewards: { string },
	-- Short player-facing hint kept here so the level build stays data-driven.
	HintRu: string,
}

export type SpawnEntry = {
	Kind: "Enemy" | "Item" | "Weapon" | "Key" | "PlayerStart" | "Exit",
	Id: string,
	-- Position in map units relative to the level origin (converted at build).
	X: number,
	Y: number,
	Z: number,
	YawDegrees: number,
	-- Skill sets this thing appears on (P_SpawnMapThing options bits).
	SkillSets: { "Light" | "Medium" | "Hard" },
	-- Tag linking the thing to a door, lift, or secret.
	Tag: string?,
}

export type LevelDef = {
	Id: string,
	Number: number,
	NameEn: string,
	NameRu: string,
	-- Par time in seconds, straight from cpars[] in g_game.c.
	ParTimeSeconds: number,
	MusicReference: string,
	StartingWeapon: string,
	StartingAmmo: { Bullets: number, Shells: number, Rockets: number, Cells: number },
	TextureSets: {
		Walls: { string },
		Floors: { string },
		Ceilings: { string },
		Skies: { string },
	},
	Secrets: { SecretDef },
	-- Kept purposefully empty until the LevelBuilder step; see the header note.
	Spawns: { SpawnEntry },
	NextLevel: string?,
	ExitSecretAvailable: boolean,
}

local LevelData_MAP01: LevelDef = {
	Id = "MAP01",
	Number = 1,
	NameEn = "Entryway",
	NameRu = "ПАРАДНЫЙ ВХОД",
	-- g_game.c cpars[0] = 30 seconds.
	ParTimeSeconds = 30,
	MusicReference = "Running from Evil",
	StartingWeapon = "Pistol",
	StartingAmmo = { Bullets = 50, Shells = 0, Rockets = 0, Cells = 0 },

	TextureSets = {
		-- Placeholder wall sets matching the "tech base entry" look of Entryway.
		Walls = { "TechPanel", "TechStriped", "TechSupport", "UACPanel" },
		Floors = { "FloorConcrete", "FloorTread", "FloorCarpet" },
		Ceilings = { "CeilConcrete", "CeilLights" },
		Skies = { "SkyHellOvercast" },
	},

	Secrets = {
		{
			Id = "MAP01_S1",
			NameRu = "Комната с синим полом",
			Rewards = { "Stimpack", "Stimpack", "SecurityArmor" },
			HintRu = "Нажми кнопку ближе к входу",
		},
		{
			Id = "MAP01_S2",
			NameRu = "Лифт в пещере",
			Rewards = { "SecurityArmor" },
			HintRu = "Поднимись на лифте и открой стену перед собой",
		},
		{
			Id = "MAP01_S3",
			NameRu = "Переключатель за секретом 2",
			Rewards = { "Stimpack" },
			HintRu = "В секрете 2 нажми переключатель, он откроет проход к окну",
		},
		{
			Id = "MAP01_S4",
			NameRu = "Ракетомёт за блоком",
			Rewards = { "RocketLauncher", "Clip", "Clip" },
			HintRu = "Поднимись на лифте, прыгни на квадратный блок",
		},
		{
			Id = "MAP01_S5",
			NameRu = "Стена у входа в секрет 3",
			Rewards = { "Stimpack", "SecurityArmor" },
			HintRu = "Открой стену рядом со входом в секрет 3",
		},
	},

	Spawns = {},

	NextLevel = "MAP02",
	ExitSecretAvailable = false,
}

return table.freeze(LevelData_MAP01)
