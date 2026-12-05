--!strict

--[=[
	Movement configuration for the Doom-style Test Place.
	All speed and distance values are in Roblox units (studs and studs/second).
	These are tunable Roblox-space approximations of classic DOOM/GZDoom feel,
	not raw uncalibrated engine constants from the original game.
]=]

export type DiagonalMode = "ClassicAdditive" | "Normalized"

export type MovementConfigType = {
	-- Reference tick rate used to keep exponential friction frame-rate independent.
	ReferenceTickRate: number,

	-- Default run state (modern GZDoom defaults to always-run; Shift toggles walk).
	AlwaysRunDefault: boolean,

	-- Target horizontal speeds (studs/s) along a single axis.
	RunForwardSpeed: number,
	RunBackwardSpeed: number,
	RunStrafeSpeed: number,

	WalkForwardSpeed: number,
	WalkBackwardSpeed: number,
	WalkStrafeSpeed: number,

	-- Diagonal movement behavior:
	-- "ClassicAdditive": forward + strafe axes combine before clamping (classic SR40 feel).
	-- "Normalized": input vector is normalized to unit length.
	DiagonalMode: DiagonalMode,
	-- Maximum horizontal speed cap when ClassicAdditive is active (studs/s).
	MaxRunDiagonalSpeed: number,
	MaxWalkDiagonalSpeed: number,

	-- Acceleration and exponential ground friction (per ReferenceTickRate tick).
	-- Lower GroundFrictionPerTick = faster stop; higher = more DOOM-like coasting inertia.
	GroundAcceleration: number,
	GroundFrictionPerTick: number,
	StopSpeedThreshold: number,

	-- Air control when stepping off ledges (0 = none, 1 = full ground acceleration).
	AirControlScale: number,
	AirFrictionPerTick: number,

	-- Optional mechanics (disabled by default for initial ground-movement verification).
	JumpEnabled: boolean,
	JumpVelocity: number,
	CrouchEnabled: boolean,

	-- Wall-sliding and grounding probes (studs).
	CollisionRadius: number,
	GroundProbeDistance: number,
	WallProbeLookahead: number,
	MaxWallSlideIterations: number,
	MaxSlopeAngleDeg: number,

	-- Simulation clamp for large frame hitches (seconds).
	MaxDeltaTime: number,
}

local MovementConfig: MovementConfigType = {
	ReferenceTickRate = 35,

	AlwaysRunDefault = true,

	-- Calibrated starting point for Roblox character scale (~5 studs tall, 8-12 stud corridors).
	RunForwardSpeed = 30,
	RunBackwardSpeed = 27,
	RunStrafeSpeed = 25,

	WalkForwardSpeed = 16,
	WalkBackwardSpeed = 14,
	WalkStrafeSpeed = 13,

	DiagonalMode = "ClassicAdditive",
	-- ~1.28x forward speed approximates the classic SR40 diagonal boost without feeling uncontrollable.
	MaxRunDiagonalSpeed = 38.5,
	MaxWalkDiagonalSpeed = 20.5,

	-- Acceleration tuned to reach top speed briskly while preserving DOOM-like momentum.
	GroundAcceleration = 135,
	-- 0.90625 is the well-known 35 Hz friction ratio (0xE800 / 0x10000); adjust in Studio as needed.
	GroundFrictionPerTick = 0.90625,
	StopSpeedThreshold = 0.25,

	-- Nerfed Quake airaccelerate: responsive air-strafing with a hard speed cap for parkour.
	AirAccelerate = 6.0,
	AirWishSpeedCap = 12.0,
	MaxAirSpeed = 46.0,
	AirFrictionPerTick = 0.998,

	JumpEnabled = true,
	JumpVelocity = 42,
	CrouchEnabled = false,

	-- R6 character geometry: HumanoidRootPart center sits ~3.0 studs above the floor.
	CollisionRadius = 1.5,
	-- Spherecast radius (CollisionRadius * 0.65 = 0.975) + 2.25 = 3.225 studs (~0.225 stud ground margin).
	GroundProbeDistance = 2.25,
	WallProbeLookahead = 0.35,
	MaxWallSlideIterations = 3,
	MaxSlopeAngleDeg = 46,

	MaxDeltaTime = 0.1,
}

return table.freeze(MovementConfig)
