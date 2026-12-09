--!strict

--[=[
	SERVER PHYSICS CONSTANTS.

	The movement controller is CLIENT-side and writes `AssemblyLinearVelocity`
	every fixed step, but the character body is still simulated by Roblox
	between those writes. Two engine-level properties therefore have to agree
	with our model or the two fight each other:

	  * Workspace.Gravity -- the controller computes its own gravity from the
	    active profile (800 units/s^2 = 60.6 studs/s^2), so the engine must be
	    set to the same value. Leaving Roblox's default 196.2 makes the jump arc
	    shorter than the designed apex and makes the parkour mode feel far
	    heavier than CS.
	  * Terrain / parts should not apply extra drag.

	Both are set once on the server so every client agrees. A client can read
	them; it must never set them.

	The value comes from MovementConfig (which mirrors ScaleConfig), so a scale
	change moves the engine with the model instead of silently desynchronising.

	As a module it now declares MovementConfig as a dependency instead of
	reaching into the folder for it, and it reports what it set through Debug.
]=]

local RunService = game:GetService("RunService")

local PhysicsService = {
	Name = "PhysicsService",
	Dependencies = { "MovementConfig" },
}

local config: any = nil
local applied: { [string]: any } = {}

function PhysicsService.Init(_self: any, manager: any)
	config = manager:get("MovementConfig")
end

function PhysicsService.Start(_self: any, _manager: any)
	local gravity = config.Gravity
	workspace.Gravity = gravity
	applied.gravity = gravity

	--[=[
		Fixed 240 Hz physics stepping.

		Roblox defaults Workspace.PhysicsSteppingMethod to Adaptive, which assigns
		a variable rate per assembly. The movement core is a fixed-step
		simulation, so a variable engine rate means the body is integrated a
		different number of times per simulated step depending on the machine.
	]=]
	pcall(function()
		workspace.PhysicsSteppingMethod = Enum.PhysicsSteppingMethod.Fixed
		applied.stepping = "Fixed"
	end)

	pcall(function()
		workspace.GlobalWind = Vector3.zero
		applied.wind = "zero"
	end)

	--[=[
		THE HUMANOID MUST NOT FIGHT THE CONTROLLER.

		Movement is velocity-driven; the Humanoid is told not to simulate, and
		these two properties are what stop it from applying its own walk speed
		and jump power for the first frame of every life.
	]=]
	pcall(function()
		local starterPlayer = game:GetService("StarterPlayer")
		starterPlayer.CharacterWalkSpeed = 0
		-- StarterPlayer.CharacterUseJumpPower defaults to TRUE, which means the
		-- visible jump property is CharacterJumpPower and CharacterJumpHeight is
		-- hidden. Set the one that is actually in effect, otherwise the Humanoid
		-- spawns with a 50-stud jump and the first frame of every life fights
		-- the controller.
		starterPlayer.CharacterUseJumpPower = true
		starterPlayer.CharacterJumpPower = 0
	end)

	--[=[
		RECORD THE CONTRACT.

		A small folder in ReplicatedStorage so a client, a test or a person with
		the Explorer open can see what the engine was told. 800 u/s^2 divided by
		the stud gravity gives the scale -- not the other way round: the old
		attribute reported 13.2 only because it was hardcoded.
	]=]
	--[=[
		THE FOLDER IS DECLARED IN THE PROJECT, NOT BUILT HERE.

		It is a place to hang two attributes, and a person with the Explorer
		open looks for it. Creating it at runtime meant it existed only after
		this service had run, so the dump before then showed nothing -- and it
		was one more instance whose existence depended on a code path.
	]=]
	local folder = game:GetService("ReplicatedStorage"):FindFirstChild("GodlikeRuntime")
	if not folder then
		warn("[godlike physics] no GodlikeRuntime folder in ReplicatedStorage; the contract is not published. Sync the project.")
		return
	end
	local runtimeFolder = folder :: Folder
	runtimeFolder:SetAttribute("GravityStudsPerSecondSquared", gravity)
	runtimeFolder:SetAttribute("UnitsPerStud", 800 / gravity)

	print(string.format("[godlike physics] gravity = %.2f, stepping = %s", gravity, tostring(applied.stepping or "default")))
end

function PhysicsService.Debug(_self: any, _manager: any): { [string]: any }
	return {
		gravity = workspace.Gravity,
		stepping = tostring(applied.stepping or "default"),
		running = RunService:IsRunning(),
	}
end

return PhysicsService
