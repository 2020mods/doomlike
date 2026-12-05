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

local cameraController = FirstPersonCameraController.new()
local movementController = DoomMovementController.new(function(): number
	return cameraController:GetYaw()
end, function(horizontalSpeed: number, isGrounded: boolean)
	cameraController:SetMovementState(horizontalSpeed, isGrounded)
end)

local debugHud = MovementDebugHud.new(function()
	local telemetry = movementController:GetTelemetry()
	return {
		HorizontalSpeed = telemetry.HorizontalSpeed,
		ForwardInput = telemetry.ForwardInput,
		StrafeInput = telemetry.StrafeInput,
		IsGrounded = telemetry.IsGrounded,
		IsRunning = telemetry.IsRunning,
		YawDeg = math.deg(cameraController:GetYaw()),
		PitchDeg = math.deg(cameraController:GetPitch()),
		MouseLocked = cameraController:IsMouseLocked(),
	}
end)

cameraController:AttachCharacter(character :: Model)
movementController:AttachCharacter(character :: Model)

script.Destroying:Connect(function()
	debugHud:Destroy()
	movementController:Destroy()
	cameraController:Destroy()
end)
