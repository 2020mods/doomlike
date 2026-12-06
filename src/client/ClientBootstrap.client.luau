--!strict

--[=[
	Client entrypoint placed in StarterPlayer.StarterCharacterScripts.DoomlikeClient.
	Automatically starts with each spawned character (including custom R6 StarterCharacter)
	and cleans up all controllers on respawn via script.Destroying.
]=]

local Players = game:GetService("Players")

local clientRoot = script.Parent
local character = clientRoot and clientRoot.Parent
if not character or not character:IsA("Model") then
	local localPlayer = Players.LocalPlayer
	character = localPlayer.Character or localPlayer.CharacterAdded:Wait()
end

local FirstPersonCameraController =
	require(clientRoot:WaitForChild("camera"):WaitForChild("FirstPersonCameraController"))
local DoomMovementController =
	require(clientRoot:WaitForChild("movement"):WaitForChild("DoomMovementController"))
local MovementDebugHud = require(clientRoot:WaitForChild("ui"):WaitForChild("MovementDebugHud"))
local CustomLeaderboard = require(clientRoot:WaitForChild("ui"):WaitForChild("CustomLeaderboard"))
local DoomAutomap = require(clientRoot:WaitForChild("ui"):WaitForChild("DoomAutomap"))

--[=[
	The movement controller owns the fixed simulation step and is the only reader
	of the mouse delta. The camera is a pure view that it drives through StepLook,
	so look and movement can never drift apart (spec 3.4).
]=]
local cameraController = FirstPersonCameraController.new()
local movementController = DoomMovementController.new()
movementController:SetLookSink(cameraController)
movementController:SetStateCallback(function(horizontalSpeed: number, isGrounded: boolean)
	cameraController:SetMovementState(horizontalSpeed, isGrounded)
end)

local debugHud = MovementDebugHud.new(function()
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
		LastFrameSteps = telemetry.LastFrameSteps,
		WalkKeyHeld = telemetry.WalkKeyHeld,
		YawDeg = math.deg(telemetry.Yaw),
		PitchDeg = math.deg(cameraController:GetPitch()),
		MouseLocked = cameraController:IsMouseLocked(),
	}
end)

local leaderboard = CustomLeaderboard.new()
local automap = DoomAutomap.new(function(): BasePart?
	local root = (character :: Model):FindFirstChild("HumanoidRootPart")
	return if root and root:IsA("BasePart") then root else nil
end, function(): number
	return cameraController:GetYaw()
end)

-- The automap reads the mouse wheel itself; make sure it never fights the look
-- loop for the same input while it is open.

cameraController:AttachCharacter(character :: Model)
movementController:AttachCharacter(character :: Model)

script.Destroying:Connect(function()
	automap:Destroy()
	leaderboard:Destroy()
	debugHud:Destroy()
	movementController:Destroy()
	cameraController:Destroy()
end)
