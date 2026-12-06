--!strict

--[=[
	Procedural minimal test arena for calibrating Doom-style movement and camera feel:
	- Open flat yard with 8-stud reference floor strips
	- Narrow (6-stud), medium (8-stud), and wide (12-stud) corridors
	- 90-degree and 45-degree walls for wall-sliding and corner-clipping checks
	- Strafe pillars
	- Elevated ledge + ramp for testing step-offs and air control
]=]

local ARENA_FOLDER_NAME = "DoomlikeTestArena"

if workspace:FindFirstChild(ARENA_FOLDER_NAME) then
	return
end

local arena = Instance.new("Folder")
arena.Name = ARENA_FOLDER_NAME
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

-- Parkour section: auto step-up stairs (1.0, 1.5, 2.0 stud increments) in South-Center.
local stepColor = Color3.fromRGB(132, 122, 92)
makePart("StepTest_1", Vector3.new(12, 1.0, 6), CFrame.new(-8, 0.5, 46), stepColor)
makePart("StepTest_2", Vector3.new(12, 2.5, 6), CFrame.new(-8, 1.25, 52), stepColor)
makePart("StepTest_3", Vector3.new(12, 4.5, 8), CFrame.new(-8, 2.25, 59), stepColor)

--[=[
	Parkour section: gap jumps along the West side.

	Distances are derived from the movement config, not picked by eye:
	  run speed      = MovementConfig.RunForwardSpeed (~48.61 studs/s)
	  jump air time  = 2 * JumpVelocity / Gravity (~0.606 s)
	  flat reach     = ~29.4 studs at full speed

	So the gaps are 35% / 50% / 68% of the flat reach: easy, committed, and the
	maximum that still clears with a clean run-up. Pad edges are what define the
	gap, so positions are computed from the gap width rather than guessed.
]=]
local parkourColor = Color3.fromRGB(82, 112, 148)
-- Kept in sync with tests/run_luau_tests.mjs, which asserts every gap is
-- clearable from the derived jump reach in MovementConfig.
local GAP_SERIES = { 10, 15, 20 } -- studs between pad edges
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
