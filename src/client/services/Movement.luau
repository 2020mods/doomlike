--!strict

--[=[
	MOVEMENT -- the client's simulation owner.

	This module wraps MovementSystem so the controller stays a pure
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
	controller = manager:get("MovementSystem").new()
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

--[=[
	SET THE PROFILE BY NAME, not by cycling.

	`cycleProfile` walks a list, which is fine for a key that steps through
	them and useless for a settings screen that names one. Both go through
	`controller:SetProfile`, so there is one place that can refuse a profile
	the core does not know.
]=]
---@param id string
---@return boolean
function Movement.setProfile(id: string): boolean
	if not controller then
		return false
	end
	--[=[
		A NO-OP IS NOT AN EVENT.

		The settings screen applies every value at startup, so this is called
		with whatever the player already has. Printing "mode -> CS_PARKOUR" on
		a boot where nothing changed reads as a profile switch in the log, and
		the log is what we read when a switch is suspected.
	]=]
	local before = controller:GetProfileId()
	if not controller:SetProfile(id) then
		return false
	end
	if before == id then
		return true
	end
	local telemetry = controller:GetTelemetry()
	print(string.format("[godlike] mode -> %s (%.0f Hz model)", telemetry.ProfileId, telemetry.SimulationHz))
	return true
end

--- The profile in force, for a settings screen that has to draw it.
---@return string
function Movement.profileId(): string
	if not controller then
		return ""
	end
	return controller:GetProfileId()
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

--[=[
	PUT THE BODY SOMEWHERE, AND TELL THE SIMULATION.

	THE BUG THIS EXISTS FOR.

	The server owns the teleport: it is the thing that must not be
	client-authoritative, so `MapService` moves the character. But the
	movement controller integrates its own position and writes
	`HumanoidRootPart.CFrame` every step, so the server's move was undone on
	the very next frame -- the player was seen to arrive and immediately snap
	back. `MovementSystem.TeleportTo` was written to fix that and then never
	called by anything, which is the same bug with a nicer name.

	So this is the one entry point: move the controller's state, and move the
	body with it. The server's own `PivotTo` is redundant once this has run --
	the client writes the position every step anyway -- but it is what carries
	the teleport for anything that is not this local player's controller, and
	leaving it out would be relying on the client to be honest about where
	someone else is.
]=]
---@param position Vector3
function Movement.teleportTo(position: Vector3)
	if controller then
		controller:TeleportTo(position)
	end
end

return Movement
