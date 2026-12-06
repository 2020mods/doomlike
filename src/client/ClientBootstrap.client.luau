--!strict

--[=[
	Client entrypoint placed in StarterPlayer.StarterCharacterScripts.DoomlikeClient.
	Automatically starts with each spawned character (including a custom R6
	StarterCharacter) and cleans up all controllers on respawn via script.Destroying.

	Diagnostics
	-----------
	Studio reports in the wild have shown two failure modes that look identical to
	"the game is broken but the code is fine":
	  * `DoomMovementMath module ... is missing required functions` -- the module
	    reached the client EMPTY, which is a Rojo sync problem, not a code problem.
	  * `attempt to call a nil value` inside a controller -- the same thing, caught
	    further away from the cause.

	So every module is loaded through `requireModule`, which checks that the
	returned value looks like the module we expect and reports the exact path and
	the likely cause. A missing file mapping in default.project.json or an
	unsynced folder now produces one clear message instead of a stack of nil
	calls in RenderStep.
]=]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local clientRoot = script.Parent
local character = clientRoot and clientRoot.Parent
if not character or not character:IsA("Model") then
	local localPlayer = Players.LocalPlayer
	character = localPlayer.Character or localPlayer.CharacterAdded:Wait()
end

--[=[
	Requires a module and verifies it is a non-empty table carrying the named
	functions. `label` is the path a human can match in the Explorer.
]=]
local function requireModule(container: Instance, name: string, required: { string }): any
	local ok, result = pcall(function()
		return require(container:WaitForChild(name, 10) :: any)
	end)

	if not ok then
		warn(
			string.format(
				"[Doomlike] Could not require %s.%s: %s",
				container:GetFullName(),
				name,
				tostring(result)
			)
		)
		return nil
	end

	if type(result) ~= "table" then
		warn(
			string.format(
				"[Doomlike] %s.%s loaded as %s instead of a ModuleScript table. Most likely a Rojo sync issue: rebuild the place or check default.project.json covers this path.",
				container:GetFullName(),
				name,
				typeof(result)
			)
		)
		return nil
	end

	for _, field in required do
		if result[field] == nil then
			warn(
				string.format(
					"[Doomlike] %s.%s is missing `%s`. The module reached the client incomplete or empty -- re-sync the Rojo project (and confirm default.project.json maps this folder).",
					container:GetFullName(),
					name,
					field
				)
			)
			return nil
		end
	end

	return result
end

-- Shared modules first: a failure here is always a sync problem, so we stop
-- before building controllers that cannot work.
local sharedRoot = ReplicatedStorage:FindFirstChild("DoomlikeShared")
if not sharedRoot then
	warn(
		"[Doomlike] ReplicatedStorage.DoomlikeShared is missing entirely. Re-sync the Rojo project; default.project.json must map src/shared there."
	)
	return
end
sharedRoot = sharedRoot :: Instance

local configFolder = sharedRoot:FindFirstChild("config")
local movementFolder = sharedRoot:FindFirstChild("movement")
if not configFolder or not movementFolder then
	warn(
		"[Doomlike] DoomlikeShared is missing its `config` or `movement` folder. Re-sync the Rojo project."
	)
	return
end

local MovementConfig =
	requireModule(configFolder, "MovementConfig", { "FixedStepHz", "MaxStepHeight" })
local MovementProfiles = requireModule(configFolder, "MovementProfiles", { "get", "validate" })
local DoomMovementMath = requireModule(movementFolder, "DoomMovementMath", {
	"stepMode",
	"stepGoldSrcGround",
	"stepGoldSrcAir",
	"computeWishVelocity",
})

if not MovementConfig or not MovementProfiles or not DoomMovementMath then
	warn(
		"[Doomlike] Client aborted because shared movement modules did not load. See the warnings above."
	)
	return
end

local FirstPersonCameraController =
	requireModule(clientRoot:WaitForChild("camera"), "FirstPersonCameraController", { "new" })
local DoomMovementController =
	requireModule(clientRoot:WaitForChild("movement"), "DoomMovementController", { "new" })
local MovementDebugHud = requireModule(clientRoot:WaitForChild("ui"), "MovementDebugHud", { "new" })
local CustomLeaderboard =
	requireModule(clientRoot:WaitForChild("ui"), "CustomLeaderboard", { "new" })
local DoomAutomap = requireModule(clientRoot:WaitForChild("ui"), "DoomAutomap", { "new" })

if not FirstPersonCameraController or not DoomMovementController then
	warn(
		"[Doomlike] Client aborted because a controller module did not load. See the warnings above."
	)
	return
end

--[=[
	The movement controller owns the fixed simulation step and is the only reader
	of the mouse delta. The camera is a pure view that it drives through StepLook,
	so look and movement can never drift apart.
]=]
local cameraController = FirstPersonCameraController.new()
local movementController = DoomMovementController.new()
movementController:SetLookSink(cameraController)
movementController:SetStateCallback(function(horizontalSpeed: number, isGrounded: boolean)
	cameraController:SetMovementState(horizontalSpeed, isGrounded)
end)

local debugHud = if MovementDebugHud
	then MovementDebugHud.new(function()
		local telemetry = movementController:GetTelemetry()
		return {
			HorizontalSpeed = telemetry.HorizontalSpeed,
			HorizontalSpeedQuakeUnits = telemetry.HorizontalSpeedQuakeUnits,
			ForwardInput = telemetry.ForwardInput,
			StrafeInput = telemetry.StrafeInput,
			IsGrounded = telemetry.IsGrounded,
			IsRunning = telemetry.IsRunning,
			IsAirStrafing = telemetry.IsAirStrafing,
			AirAddSpeed = telemetry.AirAddSpeed,
			AirAccelSpeed = telemetry.AirAccelSpeed,
			AirWishSpeedCapped = telemetry.AirWishSpeedCapped,
			AirCurrentSpeed = telemetry.AirCurrentSpeed,
			AirBlocked = telemetry.AirBlocked,
			LastJumpSpeedGain = telemetry.LastJumpSpeedGain,
			JumpsThisAirborne = telemetry.JumpsThisAirborne,
			SimulationHz = telemetry.SimulationHz,
			ProfileId = telemetry.ProfileId,
			LastFrameSteps = telemetry.LastFrameSteps,
			WalkKeyHeld = telemetry.WalkKeyHeld,
			YawDeg = math.deg(telemetry.Yaw),
			PitchDeg = math.deg(cameraController:GetPitch()),
			MouseLocked = cameraController:IsMouseLocked(),
		}
	end)
	else nil

local leaderboard = if CustomLeaderboard then CustomLeaderboard.new() else nil
local automap = if DoomAutomap
	then DoomAutomap.new(function(): BasePart?
		local root = (character :: Model):FindFirstChild("HumanoidRootPart")
		return if root and root:IsA("BasePart") then root else nil
	end, function(): number
		return cameraController:GetYaw()
	end)
	else nil

cameraController:AttachCharacter(character :: Model)
movementController:AttachCharacter(character :: Model)

script.Destroying:Connect(function()
	if automap then
		automap:Destroy()
	end
	if leaderboard then
		leaderboard:Destroy()
	end
	if debugHud then
		debugHud:Destroy()
	end
	movementController:Destroy()
	cameraController:Destroy()
end)
