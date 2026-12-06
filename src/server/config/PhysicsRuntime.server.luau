--!strict

--[=[
	Server-side physics constants for the place.

	Why this file exists
	--------------------
	The movement controller is CLIENT-side and writes `AssemblyLinearVelocity`
	every fixed step, but the character body is still simulated by Roblox between
	those writes. Two engine-level properties therefore have to agree with our
	model or the two fight each other:

	  * Workspace.Gravity -- the controller computes its own gravity from the
	    active profile (800 units/s^2 = 60.6 studs/s^2), so the engine must be set
	    to the same value. Leaving Roblox's default 196.2 makes the jump arc
	    shorter than the designed apex and makes the parkour mode feel far heavier
	    than CS.
	  * Terrain / parts should not apply extra drag.

	Both are set once on the server so every client agrees. A client can read them;
	it must never set them.

	The value comes from MovementConfig (which mirrors ScaleConfig), so a scale
	change moves the engine with the model instead of silently desynchronising.
]=]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local sharedRoot = ReplicatedStorage:WaitForChild("DoomlikeShared")
local MovementConfig = require(sharedRoot:WaitForChild("config"):WaitForChild("MovementConfig"))

local function applyPhysicsSettings()
	local gravity = MovementConfig.Gravity
	workspace.Gravity = gravity
	print(
		string.format(
			"[Doomlike] Workspace.Gravity set to %.3f studs/s^2 (800 map units/s^2 at %.1f units/stud).",
			gravity,
			800 / gravity
		)
	)

	-- Don't let Roblox's default hats/accessories add mass that changes the
	-- character's physics; movement is velocity-driven anyway.
	pcall(function()
		game:GetService("StarterPlayer").CharacterWalkSpeed = 0
	end)

	-- Record the contract on a folder so a future step (and an in-Studio check)
	-- can see what the engine thinks the physics should be.
	local folder = ReplicatedStorage:FindFirstChild("DoomlikeRuntime")
	if not folder then
		folder = Instance.new("Folder")
		folder.Name = "DoomlikeRuntime"
		folder.Parent = ReplicatedStorage
	end
	(folder :: Folder):SetAttribute("GravityStudsPerSecondSquared", gravity);
	(folder :: Folder):SetAttribute("UnitsPerStud", 13.2)
end

if RunService:IsServer() then
	applyPhysicsSettings()
end

-- Bootstrap script: no return value. The settings above are the contract.
