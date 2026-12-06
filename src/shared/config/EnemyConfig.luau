--!strict

--[=[
	Enemy AI configuration.

	Hit points, speeds, pain chances, attacks, and drops are NOT here — they live
	in `src/shared/data/EnemyData.luau` and must stay identical to the original
	tables. This file only holds the Roblox-side AI tuning that DOOM expressed in
	BSP traversal and hard-coded ranges.

	Documented simplification (spec 6.3): classic DOOM uses BSP-based navigation
	(NEWCHASE / P_NewChaseDir with 8 directions and blockmap rejection). Roblox
	has no BSP, so chasing uses `PathfindingService` plus a steering fallback with
	stuck detection. This is intentionally "DOOM-like", not a reimplementation of
	the original pathing.
]=]

export type EnemyAIConfigType = {
	-- How often the AI re-plans a path, in seconds.
	RepathIntervalSeconds: number,
	-- Distance at which a monster stops closing and starts attacking, in studs.
	-- DOOM's melee reach is 64-20+radius map units; converted at runtime.
	PreferredAttackDistanceStuds: number,
	-- How often the monster re-checks line of sight to the player, in seconds.
	LineOfSightIntervalSeconds: number,
	-- Stuck detection: minimum progress (studs) over the window before re-pathing.
	StuckDistanceStuds: number,
	StuckWindowSeconds: number,
	-- Zig-zag amplitude for the demon's charge, in studs, and its period.
	ZigZagAmplitudeStuds: number,
	ZigZagPeriodSeconds: number,
	-- Tolerance when comparing monster/player health for infighting rules.
	InfightingEnabled: boolean,
	-- Maximum simultaneous monsters that may think per frame (budgeting).
	MaxThinkersPerFrame: number,
	-- Corpse lifetime in seconds; 0 keeps corpses forever (classic behaviour).
	CorpseLifetimeSeconds: number,
	-- Death animation speed multiplier for gibbing (xdeath states play faster).
	GibAnimationSpeed: number,
}

local EnemyAIConfig: EnemyAIConfigType = {
	RepathIntervalSeconds = 0.5,
	PreferredAttackDistanceStuds = 4,
	LineOfSightIntervalSeconds = 0.1,

	StuckDistanceStuds = 1.5,
	StuckWindowSeconds = 1.0,

	ZigZagAmplitudeStuds = 2.5,
	ZigZagPeriodSeconds = 0.8,

	InfightingEnabled = true,
	MaxThinkersPerFrame = 24,
	CorpseLifetimeSeconds = 0,
	GibAnimationSpeed = 1.25,
}

return table.freeze(EnemyAIConfig)
