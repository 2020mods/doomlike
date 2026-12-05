--!strict

local Players = game:GetService("Players")

local clientRoot = script.Parent
local FirstPersonCameraController =
	require(clientRoot:WaitForChild("camera"):WaitForChild("FirstPersonCameraController"))
local DoomMovementController =
	require(clientRoot:WaitForChild("movement"):WaitForChild("DoomMovementController"))
local MovementDebugHud = require(clientRoot:WaitForChild("ui"):WaitForChild("MovementDebugHud"))

local localPlayer = Players.LocalPlayer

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

local function onCharacterAdded(character: Model)
	cameraController:AttachCharacter(character)
	movementController:AttachCharacter(character)
end

local function onCharacterRemoving()
	movementController:DetachCharacter()
	cameraController:DetachCharacter()
end

localPlayer.CharacterAdded:Connect(onCharacterAdded)
localPlayer.CharacterRemoving:Connect(onCharacterRemoving)

if localPlayer.Character then
	onCharacterAdded(localPlayer.Character)
end

script.Destroying:Connect(function()
	debugHud:Destroy()
	movementController:Destroy()
	cameraController:Destroy()
end)
