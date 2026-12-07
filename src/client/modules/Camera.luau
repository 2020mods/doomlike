--!strict

--[=[
	CAMERA.

	Owns the first-person camera controller and its wiring to the movement
	simulation. It DEPENDS ON Movement, and that direction is deliberate:
	movement drives the view through StepLook, so the camera is the consumer.
	The reverse would be a cycle, and the manager refuses cycles by name.

	THE ORDER THIS SOLVES.

	The camera must set the movement controller's look sink BEFORE the first
	simulation step, or the first frame of mouse movement is dropped. With
	`require(script.Parent)`, that ordering was whatever the require order
	happened to be -- invisible and fragile. Now Camera simply declares Movement
	and its Init runs after Movement's, so the sink is set before Start ever
	touches the world.
]=]

local Camera = {
	Name = "Camera",
	Dependencies = { "Movement", "GameMode" },
}

local controller: any = nil
local movement: any = nil

function Camera.Init(_self: any, manager: any)
	controller = manager:get("FirstPersonCameraController").new()
	movement = manager:get("Movement")

	local movementController = movement.controller()
	if movementController then
		movementController:SetLookSink(controller)
		movementController:SetStateCallback(function(horizontalSpeed: number, isGrounded: boolean)
			controller:SetMovementState(horizontalSpeed, isGrounded)
		end)
	end
end

function Camera.Start(_self: any, _manager: any)
	local player = game:GetService("Players").LocalPlayer
	assert(player, "Camera needs a LocalPlayer")

	if player.Character then
		controller:AttachCharacter(player.Character)
	end
	player.CharacterAdded:Connect(function(character)
		controller:AttachCharacter(character)
	end)
	player.CharacterRemoving:Connect(function()
		controller:DetachCharacter()
	end)
end

function Camera.Stop(_self: any, _manager: any)
	if controller then
		controller:Destroy()
		controller = nil
	end
end

function Camera.Debug(_self: any, _manager: any): { [string]: any }
	if not controller then
		return { controller = "missing" }
	end
	return {
		yaw = string.format("%.1f", math.deg(controller:GetYaw())),
		pitch = string.format("%.1f", math.deg(controller:GetPitch())),
		mouseLocked = controller:IsMouseLocked(),
	}
end

function Camera.controller(): any
	return controller
end

return Camera
