--!strict

--[=[
	Client entrypoint placed in StarterPlayer.StarterCharacterScripts.DoomlikeClient.
	Automatically starts with each spawned character (including a custom R6
	StarterCharacter) and cleans up all controllers on respawn via script.Destroying.

	Diagnostics
	-----------
	Studio reports in the wild have shown two failure modes that look identical to
	"the game is broken but the code is fine":
	  * `DoomMovementMath module ... is missing required functions` -- the module
	    reached the client EMPTY, which is a Rojo sync problem, not a code problem.
	  * `attempt to call a nil value` inside a controller -- the same thing, caught
	    further away from the cause.

	So every module is loaded through `requireModule`, which checks that the
	returned value looks like the module we expect and reports the exact path and
	the likely cause. A missing file mapping in default.project.json or an
	unsynced folder now produces one clear message instead of a stack of nil
	calls in RenderStep.
]=]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local clientRoot = script.Parent
local character = clientRoot and clientRoot.Parent
if not character or not character:IsA("Model") then
	local localPlayer = Players.LocalPlayer
	character = localPlayer.Character or localPlayer.CharacterAdded:Wait()
end

--[=[
	Requires a module and verifies it is a non-empty table carrying the named
	functions. `label` is the path a human can match in the Explorer.
]=]
local function requireModule(container: Instance, name: string, required: { string }): any
	local ok, result = pcall(function()
		return require(container:WaitForChild(name, 10) :: any)
	end)

	if not ok then
		warn(
			string.format(
				"[Doomlike] Could not require %s.%s: %s",
				container:GetFullName(),
				name,
				tostring(result)
			)
		)
		return nil
	end

	if type(result) ~= "table" then
		warn(
			string.format(
				"[Doomlike] %s.%s loaded as %s instead of a ModuleScript table. Most likely a Rojo sync issue: rebuild the place or check default.project.json covers this path.",
				container:GetFullName(),
				name,
				typeof(result)
			)
		)
		return nil
	end

	for _, field in required do
		if result[field] == nil then
			warn(
				string.format(
					"[Doomlike] %s.%s is missing `%s`. The module reached the client incomplete or empty -- re-sync the Rojo project (and confirm default.project.json maps this folder).",
					container:GetFullName(),
					name,
					field
				)
			)
			return nil
		end
	end

	return result
end

-- Shared modules first: a failure here is always a sync problem, so we stop
-- before building controllers that cannot work.
local sharedRoot = ReplicatedStorage:FindFirstChild("DoomlikeShared")
if not sharedRoot then
	warn(
		"[Doomlike] ReplicatedStorage.DoomlikeShared is missing entirely. Re-sync the Rojo project; default.project.json must map src/shared there."
	)
	return
end
sharedRoot = sharedRoot :: Instance

local configFolder = sharedRoot:FindFirstChild("config")
local movementFolder = sharedRoot:FindFirstChild("movement")
if not configFolder or not movementFolder then
	warn(
		"[Doomlike] DoomlikeShared is missing its `config` or `movement` folder. Re-sync the Rojo project."
	)
	return
end

local MovementConfig =
	requireModule(configFolder, "MovementConfig", { "FixedStepHz", "MaxStepHeight" })
local MovementProfiles = requireModule(configFolder, "MovementProfiles", { "get", "validate" })
local DoomMovementMath = requireModule(movementFolder, "DoomMovementMath", {
	"stepMode",
	"stepGoldSrcGround",
	"stepGoldSrcAir",
	"computeWishVelocity",
})

if not MovementConfig or not MovementProfiles or not DoomMovementMath then
	warn(
		"[Doomlike] Client aborted because shared movement modules did not load. See the warnings above."
	)
	return
end

local FirstPersonCameraController =
	requireModule(clientRoot:WaitForChild("camera"), "FirstPersonCameraController", { "new" })
local DoomMovementController =
	requireModule(clientRoot:WaitForChild("movement"), "DoomMovementController", { "new" })
local MovementDebugHud = requireModule(clientRoot:WaitForChild("ui"), "MovementDebugHud", { "new" })
local CustomLeaderboard =
	requireModule(clientRoot:WaitForChild("ui"), "CustomLeaderboard", { "new" })
local DoomAutomap = requireModule(clientRoot:WaitForChild("ui"), "DoomAutomap", { "new" })

if not FirstPersonCameraController or not DoomMovementController then
	warn(
		"[Doomlike] Client aborted because a controller module did not load. See the warnings above."
	)
	return
end

--[=[
	The movement controller owns the fixed simulation step and is the only reader
	of the mouse delta. The camera is a pure view that it drives through StepLook,
	so look and movement can never drift apart.
]=]
local cameraController = FirstPersonCameraController.new()
local movementController = DoomMovementController.new()
movementController:SetLookSink(cameraController)
movementController:SetStateCallback(function(horizontalSpeed: number, isGrounded: boolean)
	cameraController:SetMovementState(horizontalSpeed, isGrounded)
end)

local debugHud = if MovementDebugHud
	then MovementDebugHud.new(function()
		local telemetry = movementController:GetTelemetry()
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
			AirCurrentSpeed = telemetry.AirCurrentSpeed,
			AirBlocked = telemetry.AirBlocked,
			LastJumpSpeedGain = telemetry.LastJumpSpeedGain,
			JumpsThisAirborne = telemetry.JumpsThisAirborne,
			SimulationHz = telemetry.SimulationHz,
			ProfileId = telemetry.ProfileId,
			LastFrameSteps = telemetry.LastFrameSteps,
			WalkKeyHeld = telemetry.WalkKeyHeld,
			YawDeg = math.deg(telemetry.Yaw),
			PitchDeg = math.deg(cameraController:GetPitch()),
			MouseLocked = cameraController:IsMouseLocked(),
		}
	end)
	else nil

local leaderboard = if CustomLeaderboard then CustomLeaderboard.new() else nil
local automap = if DoomAutomap
	then DoomAutomap.new(function(): BasePart?
		local root = (character :: Model):FindFirstChild("HumanoidRootPart")
		return if root and root:IsA("BasePart") then root else nil
	end, function(): number
		return cameraController:GetYaw()
	end)
	else nil

cameraController:AttachCharacter(character :: Model)
movementController:AttachCharacter(character :: Model)

--[=[
	Self-check. Runs after everything is attached and prints ONE block that says
	whether the place is configured correctly. This exists because the setup
	mistakes that break movement are all invisible in the Explorer unless you
	know exactly which property to look at, and "it works terribly" is not
	actionable. The block is written in plain language and names the fix.
]=]
task.spawn(function()
	task.wait(0.5)
	local ok, err = pcall(function()
		local lines: { string } = {}
		local problems = 0

		local function pass(text: string)
			table.insert(lines, "  [OK]   " .. text)
		end

		local function fail(text: string, fix: string)
			problems += 1
			table.insert(lines, "  [FAIL] " .. text)
			table.insert(lines, "         -> " .. fix)
		end

		local function info(text: string)
			table.insert(lines, "  [i]    " .. text)
		end

		local char = Players.LocalPlayer.Character
		if not char then
			return
		end

		-- 1. Gravity.
		local expectedGravity = (character :: Model):GetAttribute("DoomlikeGravity")
		local gravity = workspace.Gravity
		if math.abs(gravity - 60.606) < 0.5 then
			pass(string.format("Workspace.Gravity = %.3f (correct)", gravity))
		else
			fail(
				string.format("Workspace.Gravity = %.3f, expected about 60.606", gravity),
				"another script or a Studio session reset it; the movement controller will re-assert it, but find the culprit"
			)
		end
		local _ = expectedGravity

		-- 2. One-part body.
		local root = char:FindFirstChild("HumanoidRootPart")
		if root and root:IsA("BasePart") and root:GetAttribute("DoomlikeBody") then
			pass(
				string.format(
					"body is ONE part: %.2f x %.2f x %.2f studs, CanCollide = %s",
					root.Size.X,
					root.Size.Y,
					root.Size.Z,
					tostring(root.CanCollide)
				)
			)
			if not root.CanCollide then
				fail(
					"the body does NOT collide",
					"you will walk through walls; report this, the body was created non-colliding"
				)
			end
			if root.Anchored then
				fail(
					"the body is ANCHORED",
					"you will not move at all; the body must be unanchored"
				)
			end
		else
			fail(
				"the body was NOT converted to one part",
				"your character is still the 6-part R6 rig, so legs catch on steps and corners; SinglePartBody.Apply failed"
			)
		end

		-- 3. Humanoid must not simulate.
		local humanoid = char:FindFirstChildOfClass("Humanoid")
		if humanoid then
			if humanoid.EvaluateStateMachine == false then
				pass(
					"Humanoid.EvaluateStateMachine = false (Humanoid is not fighting the controller)"
				)
			else
				fail(
					"Humanoid.EvaluateStateMachine is still TRUE",
					"the Humanoid still applies its own physics; this is the main cause of bad movement"
				)
			end
			if humanoid.WalkSpeed ~= 0 then
				fail(
					string.format("Humanoid.WalkSpeed = %.1f, expected 0", humanoid.WalkSpeed),
					"the default walk is fighting the custom controller"
				)
			else
				pass("Humanoid.WalkSpeed = 0")
			end
		end

		-- 4. No leftover second collider.
		if char:FindFirstChild("DoomlikeMovementHull") then
			fail(
				"a second collider (DoomlikeMovementHull) exists inside the character",
				"two colliders on one character fight each other; it should have been removed"
			)
		else
			pass("no leftover second collider")
		end

		-- 5. Camera inside the body.
		local camera = workspace.CurrentCamera
		if camera and root then
			local top = root.Position.Y + root.Size.Y * 0.5
			local eye = camera.CFrame.Position.Y
			if eye < top + 0.001 then
				pass(string.format("camera is inside the body (eye %.2f below top %.2f)", eye, top))
			else
				fail(
					string.format("camera is ABOVE the body (eye %.2f, body top %.2f)", eye, top),
					"you will see over walls; reduce CameraConfig.EyeHeightOffset"
				)
			end
		end

		-- 6. Old scripts that should not exist any more.
		for _, folderName in { "StarterPlayerScripts" } do
			local sp = game:GetService("StarterPlayer"):FindFirstChild(folderName)
			if sp then
				local stale = sp:FindFirstChild("DoomlikeClient")
				if stale then
					fail(
						"a copy of DoomlikeClient exists in StarterPlayer.StarterPlayerScripts",
						"delete it: scripts must live ONLY in StarterCharacterScripts, otherwise you get TWO controllers"
					)
				end
			end
		end

		-- 7. Active profile and simulation rate.
		local telemetryOk, telemetry = pcall(function()
			return movementController:GetTelemetry()
		end)
		if telemetryOk and telemetry then
			info(
				string.format(
					"profile = %s, model = %s, simulation = %.0f Hz",
					tostring(telemetry.ProfileId),
					tostring(telemetry.FamiliesModel),
					telemetry.SimulationHz
				)
			)
		end

		local header = if problems == 0
			then "=== Doomlike self-check: ALL GOOD ==="
			else string.format("=== Doomlike self-check: %d PROBLEM(S) ===", problems)
		print("\n" .. header .. "\n" .. table.concat(lines, "\n") .. "\n")
	end)
	if not ok then
		warn("[Doomlike] self-check crashed: " .. tostring(err))
	end
end)

script.Destroying:Connect(function()
	if automap then
		automap:Destroy()
	end
	if leaderboard then
		leaderboard:Destroy()
	end
	if debugHud then
		debugHud:Destroy()
	end
	movementController:Destroy()
	cameraController:Destroy()
end)
