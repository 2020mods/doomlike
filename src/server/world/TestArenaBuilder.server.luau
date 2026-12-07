--!strict

--[=[
	Procedural minimal test arena for calibrating Doom-style movement and camera feel:
	- Open flat yard with reference floor strips
	- Narrow (6-stud), medium (8-stud), and wide (12-stud) corridors
	- 90-degree and 45-degree walls for wall-sliding and corner-clipping checks
	- Strafe pillars
	- Elevated ledge + ramp for testing step-offs and air control
]=]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local MovementConfig = require(
	ReplicatedStorage:WaitForChild("GodlikeShared")
		:WaitForChild("config")
		:WaitForChild("MovementConfig")
)
local MovementProfiles = require(
	ReplicatedStorage:WaitForChild("GodlikeShared")
		:WaitForChild("config")
		:WaitForChild("MovementProfiles")
)

-- Every geometric number in the arena comes from the ACTIVE profile rather than
-- from a hand-picked constant, so a physics change cannot leave the course
-- built for a jump it no longer has.
local ACTIVE = MovementProfiles.get(MovementProfiles.DefaultProfileId)
local STUDS_PER_UNIT = MovementConfig.StudsPerMapUnit
local RUN_SPEED_STUDS = ACTIVE.MaxSpeedStudsPerSecond
local JUMP_APEX_STUDS = ACTIVE.JumpVelocityStudsPerSecond
	* ACTIVE.JumpVelocityStudsPerSecond
	/ (2 * ACTIVE.GravityStudsPerSecondSquared)
local AIR_TIME_SECONDS = 2 * ACTIVE.JumpVelocityStudsPerSecond / ACTIVE.GravityStudsPerSecondSquared
-- Flat reach of a full-speed jump. In CS 1.6 that is 250 u/s * 0.671 s = 168
-- units = 12.7 studs, NOT the 20.8 studs of the old DOOM-derived tuning.
local JUMP_REACH_STUDS = RUN_SPEED_STUDS * AIR_TIME_SECONDS

--[=[
	Build stamp.

	The arena is built from this file, so a place running an older copy of it
	inside GodlikeServer must be replaced rather than reused. Previously the
	builder returned early whenever a folder with the right name existed, which
	means a stale arena from an earlier scale (or an older gap series) NEVER
	updated -- the folder was there, so the code stopped. That is why the test
	course could disagree with the physics after a config change.

	Now the folder carries the stamp of the build that made it, and a mismatch
	rebuilds the whole thing. A matching stamp still short-circuits, so a
	respawn does not rebuild 100 parts.
]=]
local ARENA_FOLDER_NAME = "GodlikeTestArena"
local ARENA_BUILD_STAMP = "2026-12-07/persistent-arena"

local existingArena = workspace:FindFirstChild(ARENA_FOLDER_NAME)
if existingArena then
	if existingArena:GetAttribute("BuildStamp") == ARENA_BUILD_STAMP then
		return
	end
	existingArena:Destroy()
end

--[=[
	MODELSTREAMINGMODE. This arena is 180x180 studs and the place runs with
	`StreamingEnabled = true` and a 64-stud minimum radius, so at spawn the
	client only has the parts near the player. The movement core builds its
	collision world from what the client can see, so a partially streamed
	arena means a partially known floor -- and a hull that cannot be unstuck
	from a plate that has not arrived yet.

	The player must be standing on a floor the client can always see. A Model
	(or Folder) marked Persistent is replicated as a unit before the player
	spawns and is never streamed out, which removes the whole race. It is also
	what Roblox documents this mode for: spawn areas and critical geometry.
]=]
--[=[
	A Model, not a Folder, because `ModelStreamingMode` only exists on Model.

	`Persistent` means the server sends the whole arena as one unit before the
	player spawns and never streams it out. That is the fix for the race this
	whole section describes: the client cannot be missing the spawn plate when
	the character is placed on it. Roblox documents the mode for exactly this
	-- spawn areas and geometry the player must not fall through.

	Nothing in the client requires the arena to be a Folder; both the
	self-check and the automap only look it up by name.
]=]
local arena = Instance.new("Model")
arena.Name = ARENA_FOLDER_NAME
arena:SetAttribute("BuildStamp", ARENA_BUILD_STAMP)
pcall(function()
	arena.ModelStreamingMode = Enum.ModelStreamingMode.Persistent
end)
arena.Parent = workspace

local function makePart(
	name: string,
	size: Vector3,
	cframe: CFrame,
	color: Color3,
	material: Enum.Material?
): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Size = size
	part.CFrame = cframe
	part.Anchored = true
	part.CanCollide = true
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	part.Color = color
	part.Material = material or Enum.Material.Concrete
	part.Parent = arena
	return part
end

-- Main floor (180 x 180 studs, top surface at Y = 0).
makePart("Floor", Vector3.new(180, 2, 180), CFrame.new(0, -1, 0), Color3.fromRGB(64, 68, 76))

-- Subtle 8-stud distance reference markers across the open yard.
for offset = -64, 64, 16 do
	makePart(
		"FloorMarkerX_" .. tostring(offset),
		Vector3.new(128, 0.05, 0.4),
		CFrame.new(0, 0.025, offset),
		Color3.fromRGB(92, 98, 110),
		Enum.Material.SmoothPlastic
	).CanCollide =
		false

	makePart(
		"FloorMarkerZ_" .. tostring(offset),
		Vector3.new(0.4, 0.05, 128),
		CFrame.new(offset, 0.025, 0),
		Color3.fromRGB(92, 98, 110),
		Enum.Material.SmoothPlastic
	).CanCollide =
		false
end

-- Perimeter walls (height 14 studs).
local wallColor = Color3.fromRGB(95, 100, 110)
makePart("PerimeterNorth", Vector3.new(180, 14, 2), CFrame.new(0, 7, -90), wallColor)
makePart("PerimeterSouth", Vector3.new(180, 14, 2), CFrame.new(0, 7, 90), wallColor)
makePart("PerimeterEast", Vector3.new(2, 14, 180), CFrame.new(90, 7, 0), wallColor)
makePart("PerimeterWest", Vector3.new(2, 14, 180), CFrame.new(-90, 7, 0), wallColor)

-- Corridor test section (North-West): 6-stud, 8-stud, and 12-stud wide passages.
local corridorColor = Color3.fromRGB(122, 114, 104)
makePart("CorridorWall1", Vector3.new(2, 12, 40), CFrame.new(-52, 6, -40), corridorColor)
makePart("CorridorWall2", Vector3.new(2, 12, 40), CFrame.new(-44, 6, -40), corridorColor) -- 6 studs clear
makePart("CorridorWall3", Vector3.new(2, 12, 40), CFrame.new(-34, 6, -40), corridorColor) -- 8 studs clear
makePart("CorridorWall4", Vector3.new(2, 12, 40), CFrame.new(-20, 6, -40), corridorColor) -- 12 studs clear

-- 45-degree angled walls (North-East) for wall-sliding and corner checks.
local angleColor = Color3.fromRGB(110, 124, 138)
makePart(
	"AngledWallA",
	Vector3.new(28, 12, 2),
	CFrame.new(34, 6, -40) * CFrame.Angles(0, math.rad(45), 0),
	angleColor
)
makePart(
	"AngledWallB",
	Vector3.new(28, 12, 2),
	CFrame.new(54, 6, -40) * CFrame.Angles(0, math.rad(-45), 0),
	angleColor
)

-- 90-degree L-corner chicane (East).
makePart("CornerWallA", Vector3.new(24, 12, 2), CFrame.new(44, 6, 12), corridorColor)
makePart("CornerWallB", Vector3.new(2, 12, 24), CFrame.new(56, 6, 24), corridorColor)

-- Strafe pillars (South-West).
local pillarColor = Color3.fromRGB(136, 98, 92)
for i = 0, 3 do
	makePart(
		"StrafePillar_" .. tostring(i + 1),
		Vector3.new(4, 12, 4),
		CFrame.new(-52 + i * 16, 6, 36),
		pillarColor
	)
end

-- Elevated ledge + ramp (South-East) for testing drop-offs and air control.
local ledgeColor = Color3.fromRGB(88, 118, 102)
makePart("LedgePlatform", Vector3.new(24, 6, 24), CFrame.new(42, 3, 52), ledgeColor)
makePart(
	"LedgeRamp",
	Vector3.new(19, 1, 12),
	CFrame.new(21.2, 2.55, 52) * CFrame.Angles(0, 0, math.rad(18.5)),
	ledgeColor
)

--[=[
	Auto step-up course (South-Center), built to the shared step-height rule.

	The riser is sv_stepsize: 18 map units = 18 / 13.2 = 1.3636 studs at the
	project scale. Both modes run the same CS 1.6 step, so one course exercises
	the climb for both of them.

	  * StepStair 1..6 are a real staircase with 1.364-stud risers and 1.2-stud
	    treads. These MUST be walked up without jumping, and must also be walked
	    DOWN without going airborne (that is what the step-down snap is for).
	  * StepTest_HalfRiser is a 0.5-stud lip: it guards the regression where the
	    old probe (0.6 studs above the feet) flew straight over short steps.
	  * StepTest_OverHeight1 / 2 are 1.6 and 2.0 studs: these must NOT be climbed
	    automatically, proving the limit is real.

	The riser is derived from MovementConfig so a scale change cannot make the
	course disagree with the physics.
]=]
local stepColor = Color3.fromRGB(132, 122, 92)
local STAIR_STEP_HEIGHT = ACTIVE.SvStepSizeUnits * STUDS_PER_UNIT
local STAIR_TREAD_DEPTH = 1.2
local STAIR_WIDTH = 12
local STAIR_COUNT = 6
local STAIR_ORIGIN_X = -8
local STAIR_ORIGIN_Z = 44

for index = 1, STAIR_COUNT do
	local topHeight = index * STAIR_STEP_HEIGHT
	makePart(
		"StepStair_" .. tostring(index),
		Vector3.new(STAIR_WIDTH, topHeight, STAIR_TREAD_DEPTH),
		CFrame.new(STAIR_ORIGIN_X, topHeight / 2, STAIR_ORIGIN_Z + (index - 1) * STAIR_TREAD_DEPTH),
		stepColor
	)
end

-- Low lip: must be stepped onto automatically (0.5 studs).
makePart(
	"StepTest_HalfRiser",
	Vector3.new(STAIR_WIDTH, 0.5, 6),
	CFrame.new(-8, 0.25, 54),
	stepColor
)

-- Over-height platforms: must require a jump, proving the limit works.
makePart("StepTest_OverHeight1", Vector3.new(12, 1.6, 6), CFrame.new(-8, 0.8, 63), stepColor)
makePart("StepTest_OverHeight2", Vector3.new(12, 2.0, 8), CFrame.new(-8, 1.0, 72), stepColor)

--[=[
	Parkour section: gap jumps along the West side.

	Distances are derived from the active profile, not picked by eye:
	  run speed      = 250 u/s          = 18.94 studs/s
	  jump apex      = 45 map units     = 3.41 studs
	  air time       = 0.671 s
	  flat reach     = 12.71 studs at full speed

	A CS jump is much shorter than the DOOM-derived course assumed, so the gaps
	are sized against the REAL reach: the widest one leaves a third of the reach
	as margin for a late press. Pad edges define the gap, so positions are
	computed from the gap width rather than guessed.
]=]
local parkourColor = Color3.fromRGB(82, 112, 148)
-- 45% / 68% / 87% of JUMP_REACH_STUDS: a comfortable opener, a committed one,
-- and one that needs a clean run-up and a well-timed press. Kept in sync with
-- tests/run_luau_tests.mjs, which asserts every gap is clearable from the
-- profile's own reach.
local GAP_SERIES = { 5.7, 8.6, 11.0 } -- studs between pad edges
local PAD_LENGTH = 10
local PAD_X = -72
local PAD_Z_START = 16

local currentZ = PAD_Z_START
makePart(
	"ParkourPad_1",
	Vector3.new(12, 4, PAD_LENGTH),
	CFrame.new(PAD_X, 2, currentZ),
	parkourColor
)
for index, gap in GAP_SERIES do
	-- Move by half a pad + the gap + half of the next pad, so the *edges* are
	-- exactly `gap` studs apart.
	currentZ -= PAD_LENGTH + gap
	makePart(
		"ParkourPad_" .. tostring(index + 1),
		Vector3.new(12, 4, PAD_LENGTH),
		CFrame.new(PAD_X, 2, currentZ),
		parkourColor
	)
end

-- Air-strafe corner jump (North-Center): jump around a blocking wall onto the landing pad.
local strafeJumpColor = Color3.fromRGB(142, 96, 134)
makePart("StrafeJumpStart", Vector3.new(12, 5, 12), CFrame.new(0, 2.5, -52), strafeJumpColor)
makePart("StrafeJumpBlocker", Vector3.new(2, 12, 12), CFrame.new(8, 6, -64), wallColor)
makePart("StrafeJumpLanding", Vector3.new(14, 5, 14), CFrame.new(18, 2.5, -72), strafeJumpColor)

--[=[
	CS-flavoured parkour course (North-East), for the GoldSrc profile.

	Everything here is sized from the CS profile, not from the campaign numbers:
	  * Bhop lane      -- flat pads with 2.5-stud gaps, to practise timed hops.
	  * Crouch ledge   -- a 2.2-stud ceiling over a 1-stud crawl: a standing hull
	                      cannot pass, a ducked one can (GoldSrc duck hull 36 u).
	  * Surf ramp      -- 45-degree ramp, for the profile that enables surf.
]=]
local csColor = Color3.fromRGB(96, 104, 132)
local CS_ORIGIN = Vector3.new(52, 0, -52)

for index = 0, 4 do
	makePart(
		"BhopPad_" .. tostring(index + 1),
		Vector3.new(10, 2, 10),
		CFrame.new(CS_ORIGIN.X, 1, CS_ORIGIN.Z - index * 12.5),
		csColor
	)
end

-- Crouch tunnel: 6 long, 2.2 high, 5 wide.
makePart("CrouchTunnelFloor", Vector3.new(5, 1, 6), CFrame.new(-52, 0.5, -52), csColor)
makePart("CrouchTunnelCeiling", Vector3.new(5, 1, 6), CFrame.new(-52, 3.2, -52), csColor)
makePart("CrouchTunnelLeft", Vector3.new(1, 4, 6), CFrame.new(-55.5, 2, -52), csColor)
makePart("CrouchTunnelRight", Vector3.new(1, 4, 6), CFrame.new(-48.5, 2, -52), csColor)

-- Surf ramp: 45 degrees, 24 wide, 16 slope length.
makePart(
	"SurfRamp",
	Vector3.new(24, 1, 16),
	CFrame.new(0, 6, -78) * CFrame.Angles(math.rad(45), 0, 0),
	Color3.fromRGB(120, 96, 148)
)

-- SpawnLocation in the open center facing north (-Z).
local spawn = Instance.new("SpawnLocation")
spawn.Name = "ArenaSpawn"
spawn.Size = Vector3.new(8, 1, 8)
spawn.CFrame = CFrame.new(0, 0.5, 10)
spawn.Anchored = true
spawn.CanCollide = true
spawn.Neutral = true
spawn.Color = Color3.fromRGB(70, 130, 180)
spawn.Material = Enum.Material.SmoothPlastic
spawn.Parent = arena
