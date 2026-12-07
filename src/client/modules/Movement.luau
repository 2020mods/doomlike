--!strict

--[=[
	MOVEMENT -- the client's simulation owner.

	This module wraps GoldSrcController so the controller stays a pure
	simulation object with no knowledge of the module graph. Everything that
	used to live at the top of ClientBootstrap -- creating the controller,
	attaching the character, the M-key profile cycle -- lives here now, and the
	bootstrap does not know any of it.

	WHAT IT OWNS.

	  * the controller instance
	  * the character attachment
	  * the profile cycle (M)
	  * the action summary wiring

	WHAT IT DOES NOT OWN.

	The camera. Movement drives it through a look sink, and that wiring is done
	in Camera, which asks for Movement -- one direction only. If Movement asked
	for Camera, the two would be a cycle and the manager would refuse the graph,
	which is the point of declaring dependencies instead of requiring siblings.
]=]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")

local Movement = {
	Name = "Movement",
	Dependencies = { "GameMode" },
}

local controller: any = nil
local profileOrder = { "RETRO_CAMPAIGN", "CS_PARKOUR", "CS_PARKOUR_SURF" }
local connection: RBXScriptConnection? = nil
local characterConnections: { RBXScriptConnection } = {}

function Movement.Init(_self: any, manager: any)
	controller = manager:get("GoldSrcController").new()
end

function Movement.Start(_self: any, manager: any)
	local player = Players.LocalPlayer
	assert(player, "Movement needs a LocalPlayer")

	local function attach(character: Model)
		for _, c in characterConnections do
			c:Disconnect()
		end
		table.clear(characterConnections)
		controller:AttachCharacter(character)
		table.insert(
			characterConnections,
			player.CharacterRemoving:Connect(function()
				controller:DetachCharacter()
			end)
		)
	end

	if player.Character then
		task.spawn(attach, player.Character)
	end
	table.insert(
		characterConnections,
		player.CharacterAdded:Connect(function(character)
			task.spawn(attach, character)
		end)
	)

	-- The look sink is set by Camera, which depends on this module. Nothing to
	-- do here.
	connection = UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
		if processed then
			return
		end
		if input.KeyCode == Enum.KeyCode.M then
			Movement.cycleProfile()
		end
	end)
end

function Movement.cycleProfile()
	local current = controller:GetProfileId()
	local index = table.find(profileOrder, current) or 1
	local nextId = profileOrder[(index % #profileOrder) + 1]
	if controller:SetProfile(nextId) then
		local telemetry = controller:GetTelemetry()
		print(string.format("[godlike] mode -> %s (%.0f Hz model)", nextId, telemetry.SimulationHz))
	end
end

function Movement.Stop(_self: any, _manager: any)
	if connection then
		connection:Disconnect()
		connection = nil
	end
	for _, c in characterConnections do
		c:Disconnect()
	end
	table.clear(characterConnections)
	if controller then
		controller:Destroy()
		controller = nil
	end
end

function Movement.Debug(_self: any, _manager: any): { [string]: any }
	if not controller then
		return { controller = "missing" }
	end
	local telemetry = controller:GetTelemetry()
	return {
		profile = telemetry.ProfileId,
		speed = string.format("%.2f", telemetry.HorizontalSpeed),
		grounded = telemetry.IsGrounded,
		hz = string.format("%.0f", telemetry.SimulationHz),
	}
end

--- The controller, for Camera. Not part of the manager API: Camera declares
--- Movement as a dependency and asks for this one thing.
function Movement.controller(): any
	return controller
end

return Movement
