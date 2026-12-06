--!strict

--[=[
	MAP02 "Underhalls" — data only.

	Same scope note as MAP01: metadata, par time, route, keys, the single secret,
	and texture sets are final; geometry and the spawn list arrive in step 7.

	Verified references:
	  - DOOM II `cpars[]` in `g_game.c`: map 2 = 90 seconds (1:30).
	  - Secret exit to MAP33 exists only on the Xbox port and is NOT implemented
	    (specification section 8.3).
	  - First appearance of the super shotgun and of the fast doors.
	  - Water: the starting river, the round water corridor, and the blue-key pools.
]=]

export type SecretDef = {
	Id: string,
	NameRu: string,
	Rewards: { string },
	HintRu: string,
}

export type LevelDef = {
	Id: string,
	Number: number,
	NameEn: string,
	NameRu: string,
	ParTimeSeconds: number,
	MusicReference: string,
	TextureSets: {
		Walls: { string },
		Floors: { string },
		Ceilings: { string },
		Skies: { string },
	},
	Water: {
		SurfaceTexture: string,
		AnimationFrames: number,
		AnimationFps: number,
		DamagePerSecond: number,
		IsSwimmable: boolean,
	},
	Route: { string },
	KeySequence: { string },
	FastDoors: boolean,
	Secrets: { SecretDef },
	SuperShotgunLocation: {
		Area: string,
		BehindDoor: string,
	},
	SecretExitToMAP33: boolean,
	Spawns: { any },
	NextLevel: string?,
	ExitSecretAvailable: boolean,
}

local LevelData_MAP02: LevelDef = {
	Id = "MAP02",
	Number = 2,
	NameEn = "Underhalls",
	NameRu = "ПОДЗЕМНЫЕ ХОДЫ",
	-- g_game.c cpars[1] = 90 seconds.
	ParTimeSeconds = 90,
	MusicReference = "The Healer Stalks",

	TextureSets = {
		Walls = { "BrickDark", "BrickMossy", "TechSupport", "PipeWall" },
		Floors = { "FloorConcrete", "FloorRust", "FloorWet" },
		Ceilings = { "CeilConcrete", "CeilLights" },
		Skies = { "SkyHellOvercast" },
	},

	-- Water needs its own animated placeholder set; declared here, built later.
	Water = {
		SurfaceTexture = "WaterRiver",
		AnimationFrames = 4,
		AnimationFps = 4,
		DamagePerSecond = 0,
		IsSwimmable = false,
	},

	-- The documented route, kept as data so LevelBuilder can assert coverage.
	Route = {
		"River",
		"Stairs",
		"Door",
		"SwitchThatOpensBarricade",
		"HouseWithWindow",
		"RedKeycardOnStairs",
		"RedGrates",
		"SwitchThatOpensWestBarricade",
		"LowerTunnelsWithBarrels",
		"BlueKeycard",
		"BlueDoor",
		"Stairs",
		"SecondBlueDoor",
		"Exit",
	},

	KeySequence = { "RedKeycard", "BlueKeycard" },

	FastDoors = true,

	Secrets = {
		{
			Id = "MAP02_S1",
			NameRu = "Западная стена у красной карты",
			Rewards = { "SecurityArmor" },
			-- Community walkthroughs also describe a teleport back to the start;
			-- it is a quality-of-life shortcut, not a second secret.
			HintRu = "У красной карты открой западную стену",
		},
	},

	-- The super shotgun sits behind the UAC door in the east tunnel.
	SuperShotgunLocation = {
		Area = "EastTunnelComputerRoom",
		BehindDoor = "UACBlastDoor",
	},

	-- Deliberately absent (Xbox-only platform exclusive).
	SecretExitToMAP33 = false,

	Spawns = {},

	NextLevel = nil,
	ExitSecretAvailable = false,
}

return table.freeze(LevelData_MAP02)
