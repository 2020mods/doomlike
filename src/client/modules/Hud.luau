--!strict

--[=[
	THE DEBUG HUD.

	Owns the telemetry HUD and -- this is the part that matters -- its
	VISIBILITY RULE, which is: visible only while GameMode says Playing.

	WHY THE RULE LIVES HERE RATHER THAN IN THE BOOTSTRAP.

	It used to be enforced in two places (the deploy callback raised it, and a
	mode subscription set it) which is two chances to disagree. The module that
	owns the HUD owns when the HUD is on screen, and it reads the one piece of
	state that says whether the game is running.
]=]

local Players = game:GetService("Players")

local Hud = {
	Name = "Hud",
	Dependencies = { "GameMode", "Movement", "Camera", "MovementDebugHud" },
}

local hud: any = nil
local gameMode: any = nil
local movement: any = nil
local camera: any = nil
local subscription: (() -> ())? = nil

function Hud.Init(_self: any, manager: any)
	gameMode = manager:get("GameMode")
	movement = manager:get("Movement")
	camera = manager:get("Camera")
end

function Hud.Start(_self: any, manager: any)
	local factory = manager:get("MovementDebugHud")

	hud = factory.new(function()
		local telemetry = movement.controller():GetTelemetry()
		local cameraController = camera.controller()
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
			AirCurrentSpeed = telemetry.HorizontalSpeed,
			AirBlocked = telemetry.AirAddSpeed > 0 and telemetry.AirAccelSpeed <= 0,
			LastJumpSpeedGain = telemetry.LastJumpSpeedGain,
			JumpsThisAirborne = telemetry.JumpsThisAirborne,
			SimulationHz = telemetry.SimulationHz,
			ProfileId = telemetry.ProfileId,
			LastFrameSteps = telemetry.LastFrameSteps,
			WalkKeyHeld = telemetry.WalkKeyHeld,
			YawDeg = math.deg(telemetry.Yaw),
			WorldForward = tostring(telemetry.WorldForward),
			WorldRight = tostring(telemetry.WorldRight),
			CameraForward = tostring(telemetry.CameraForward),
			PitchDeg = math.deg(cameraController:GetPitch()),
			MouseLocked = cameraController:IsMouseLocked(),
		}
	end)

	subscription = gameMode.onChange(function(mode: string)
		if hud then
			hud:SetVisible(mode == "Playing")
		end
	end)
end

function Hud.Stop(_self: any, _manager: any)
	if subscription then
		subscription()
		subscription = nil
	end
	if hud then
		hud:Destroy()
		hud = nil
	end
end

function Hud.Debug(_self: any, _manager: any): { [string]: any }
	return {
		visible = hud ~= nil and hud:IsVisible(),
	}
end

return Hud
