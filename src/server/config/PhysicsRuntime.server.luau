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

local sharedRoot = ReplicatedStorage:WaitForChild("GodlikeShared")
local MovementConfig = require(sharedRoot:WaitForChild("config"):WaitForChild("MovementConfig"))

local function applyPhysicsSettings()
	local gravity = MovementConfig.Gravity
	workspace.Gravity = gravity

	--[=[
		Fixed 240 Hz physics stepping.

		Roblox defaults Workspace.PhysicsSteppingMethod to Adaptive, which assigns
		each assembly its own rate (60, 120 or 240 Hz). A character that has its
		velocity written every frame by a custom controller is exactly the case
		Roblox documents as needing Fixed:

			"some games should use Fixed mode (240 Hz), including: games that
			 require highly accurate simulations and stability"

		Adaptive would resample our 60/100 Hz model step onto a 60 Hz solver
		island, which shows up in play as position stepping and jitter against
		walls. Fixed removes that whole variable.
	]=]
	pcall(function()
		workspace.PhysicsSteppingMethod = Enum.PhysicsSteppingMethod.Fixed
	end)
	print(
		string.format(
			"[godlike] Workspace.Gravity set to %.3f studs/s^2 (800 map units/s^2 at %.2f units/stud).",
			gravity,
			800 / gravity
		)
	)

	-- Don't let Roblox's default hats/accessories add mass that changes the
	-- character's physics; movement is velocity-driven anyway.
	pcall(function()
		local starterPlayer = game:GetService("StarterPlayer")
		starterPlayer.CharacterWalkSpeed = 0
		-- StarterPlayer.CharacterUseJumpPower defaults to TRUE, which means the
		-- visible jump property is CharacterJumpPower and CharacterJumpHeight is
		-- hidden (Roblox docs). Set the one that is actually in effect, otherwise
		-- the Humanoid spawns with a 50-stud jump and the first frame of every
		-- life fights the controller.
		starterPlayer.CharacterUseJumpPower = true
		starterPlayer.CharacterJumpPower = 0
	end)

	-- Record the contract on a folder so a future step (and an in-Studio check)
	-- can see what the engine thinks the physics should be.
	local folder = ReplicatedStorage:FindFirstChild("GodlikeRuntime")
	if not folder then
		folder = Instance.new("Folder")
		folder.Name = "GodlikeRuntime"
		folder.Parent = ReplicatedStorage
	end
	-- 800 u/s^2 divided by the stud gravity gives the scale, not the other way
	-- round: the attribute used to report 13.2 only because it was hardcoded.
	local runtimeFolder = folder :: Folder
	runtimeFolder:SetAttribute("GravityStudsPerSecondSquared", gravity)
	runtimeFolder:SetAttribute("UnitsPerStud", 800 / gravity)
end

if RunService:IsServer() then
	applyPhysicsSettings()
end

-- Bootstrap script: no return value. The settings above are the contract.
