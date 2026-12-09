--!strict

--[=[
	THE OVERLAYS.

	The automap and the parkour leaderboard. Grouped because they share a
	lifetime and a rule: they exist for the whole session, they are not part of
	the menu, and neither one may be created twice.

	WHY GROUPED AND NOT ONE MODULE EACH.

	They have no dependency between them and no logic beyond construction. Two
	modules of eight lines each would be two files to open to answer "where is
	the automap created" -- the grouping is the smaller lie. When either grows
	behaviour of its own, it gets its own module and this one calls it.
]=]

--[=[
	SETTINGS IS A DEPENDENCY, NOT A LUXURY.

	The leaderboard must not open under the settings modal, and the only thing
	that knows whether the modal is up is the service that owns it. Asking it
	through a dependency means the two cannot be constructed in an order where
	the question has no answer.
]=]
local Overlays = {
	Name = "Overlays",
	--[=[
	THE GATE IS NOW THE GAME MENU, NOT THE SETTINGS MODAL.

	Tab is refused while the tilde page is up: the page is a full sheet with a
	released cursor, and a roster sliding in over it reads as the page being
	broken. The old gate asked the settings modal, which no longer exists as a
	thing you can open.

	`GameMenuService` depends on `Run` and `Speed`; this module depends on
	neither, so asking it here adds no cycle.
]=]
Dependencies = { "Camera", "Movement", "GameMenuService", "Automap", "LeaderboardPanel" },
}

--[=[
	THE CHECKPOINT REDUCER, REQUIRED AT THE TOP.

	An inline `require` inside a lambda runs on the first Tab, which makes the
	first Tab slower than every other one and makes a missing module a runtime
	error instead of a load failure. It is a pure shared module, so it can be
	required with the rest.
]=]
local Checkpoints = require(game:GetService("ReplicatedStorage").Shared.maps.Checkpoints)

local automap: any = nil
local leaderboard: any = nil

function Overlays.Start(_self: any, manager: any)
	local camera = manager:get("Camera")
	local player = game:GetService("Players").LocalPlayer

	local gameMenu = manager:get("GameMenuService")
	local speed = manager:get("Speed")
	leaderboard = manager:get("LeaderboardPanel").new(function()
		return gameMenu.isOpen()
	end, function()
		-- The local player's own run, for the row with their name on it. The
		-- clock and the checkpoint state live on this machine, so the roster
		-- merges them in rather than pretending the server knows.
		local state = speed and speed.runState and speed.runState()
		if not state then
			return nil
		end
		return {
			Stage = if state.Stage ~= "" then state.Stage else nil,
			Respawns = state.Respawns,
			Ranked = Checkpoints.ranked(state),
		}
	end)

	local factory = manager:get("Automap")
	automap = factory.new(function(): BasePart?
		local character = player and player.Character
		if not character then
			return nil
		end
		local root = character:FindFirstChild("HumanoidRootPart")
		return if root and root:IsA("BasePart") then root else nil
	end, function(): number
		local controller = camera.controller()
		return if controller then controller:GetYaw() else 0
	end)
end

function Overlays.Stop(_self: any, _manager: any)
	if automap then
		automap:Destroy()
		automap = nil
	end
	if leaderboard then
		leaderboard:Destroy()
		leaderboard = nil
	end
end

function Overlays.Debug(_self: any, _manager: any): { [string]: any }
	return {
		automap = automap ~= nil,
		leaderboard = leaderboard ~= nil,
	}
end

return Overlays
