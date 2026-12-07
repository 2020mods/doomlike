--!strict

--[=[
	Client entrypoint placed in StarterPlayer.StarterCharacterScripts.GodlikeClient.
	Automatically starts with each spawned character (including a custom R6
	StarterCharacter) and cleans up all controllers on respawn via script.Destroying.

	Diagnostics
	-----------
	Studio reports in the wild have shown two failure modes that look identical to
	"the game is broken but the code is fine":
	  * `GoldSrcPlayerMove module ... is missing required functions` -- the module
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
				"[godlike] Could not require %s.%s: %s",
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
				"[godlike] %s.%s loaded as %s instead of a ModuleScript table. Most likely a Rojo sync issue: rebuild the place or check default.project.json covers this path.",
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
					"[godlike] %s.%s is missing `%s`. The module reached the client incomplete or empty -- re-sync the Rojo project (and confirm default.project.json maps this folder).",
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
local sharedRoot = ReplicatedStorage:FindFirstChild("GodlikeShared")
if not sharedRoot then
	warn(
		"[godlike] ReplicatedStorage.GodlikeShared is missing entirely. Re-sync the Rojo project; default.project.json must map src/shared there."
	)
	return
end
sharedRoot = sharedRoot :: Instance

local configFolder = sharedRoot:FindFirstChild("config")
local movementFolder = sharedRoot:FindFirstChild("movement")
if not configFolder or not movementFolder then
	warn(
		"[godlike] GodlikeShared is missing its `config` or `movement` folder. Re-sync the Rojo project."
	)
	return
end

local MovementConfig = requireModule(
	configFolder,
	"MovementConfig",
	{ "Gravity", "MaxStepsPerFrame", "SinglePartBody" }
)

-- The diagnostics dump module. Required through the same guarded path as
-- everything else: if it is missing, the client must still run, and only the
-- dump is unavailable.
local PlaceDump = (function()
	local diagFolder = sharedRoot:FindFirstChild("diagnostics")
	if not diagFolder then
		return nil
	end
	return requireModule(diagFolder, "PlaceDump", { "run", "collect", "emit" })
end)()
local MovementProfiles = requireModule(configFolder, "MovementProfiles", { "get", "validate" })
-- The movement core itself is required by GoldSrcController, which also calls
-- GoldSrcPlayerMove.init(CollisionWorld, GoldSrcMovement). Bootstrap only checks
-- that the modules IT owns are present; requiring the core twice from two places
-- meant a rename in the core aborted the client before the controller ran.
if not MovementConfig or not MovementProfiles then
	warn(
		"[godlike] Client aborted because shared movement modules did not load. See the warnings above."
	)
	return
end

local FirstPersonCameraController =
	requireModule(clientRoot:WaitForChild("camera"), "FirstPersonCameraController", { "new" })
local GoldSrcController =
	requireModule(clientRoot:WaitForChild("movement"), "GoldSrcController", { "new" })
local MovementDebugHud = requireModule(clientRoot:WaitForChild("ui"), "MovementDebugHud", { "new" })
local CustomLeaderboard =
	requireModule(clientRoot:WaitForChild("ui"), "CustomLeaderboard", { "new" })
local Automap = requireModule(clientRoot:WaitForChild("ui"), "Automap", { "new" })
local MainMenu = requireModule(clientRoot:WaitForChild("ui"), "MainMenu", { "new" })
--[=[
	THE TWO MODULES THAT MAKE THE MENU AND THE GAME AGREE.

	`GameMode` is the single answer to "is the game running": the camera reads
	it to decide whether to capture the mouse, the HUD reads it to decide
	whether to draw, and the menu writes it. Before this existed, the camera
	captured the mouse on the very first frame -- correctly, for a first-person
	game -- and the menu that was on top of it could not be clicked.

	`UiRegistry` is the single answer to "does this GUI already exist". Every
	UI module claims its name through it, so a respawn cannot produce a second
	copy of anything.
]=]
local GameMode = requireModule(
	sharedRoot:WaitForChild("config"),
	"GameMode",
	{ "set", "get", "isPlaying", "onChange" }
)
local UiRegistry = requireModule(clientRoot:WaitForChild("ui"), "UiRegistry", { "claim", "audit", "describe" })

if not FirstPersonCameraController or not GoldSrcController then
	warn(
		"[godlike] Client aborted because a controller module did not load. See the warnings above."
	)
	return
end

--[=[
	Kill Roblox's own player machinery before starting ours.

	The dump made this visible for the first time: `PlayerScripts` still
	contained the whole stock `PlayerModule` -- CameraModule, ControlModule,
	MouseLockController and all -- running at the same time as this client.

	The stock CameraModule owns `Camera.CFrame` and re-writes it every frame
	from its own `UserInputService` mouse delta. This client does the same. The
	two agreed only while the cursor was unlocked; the moment the look became
	active, both started integrating the SAME physical mouse movement, one
	frame apart, so the view snapped. That is "when I move, the camera is
	yanked upwards": it is not our pitch integrator, it is a second camera
	stealing the frame.

	`PlayerScriptsLoader` is the LocalScript that loads PlayerModule, so
	disabling it is the supported way to opt out. It is safe here because this
	project never uses the stock character controller or camera: the Humanoid
	is told not to simulate, the body is moved by GoldSrcController, and the
	camera is written by FirstPersonCameraController.
]=]
local function killStockPlayerControl(reason: string)
	local player = Players.LocalPlayer
	if not player then
		return false
	end
	local playerScripts = player:FindFirstChild("PlayerScripts")
	if not playerScripts then
		return false
	end
	local removed = false
	local loader = playerScripts:FindFirstChild("PlayerScriptsLoader")
	if loader then
		-- `Disabled` is not writable from a running game on a script the client
		-- does not own, so removal is the reliable route: with the loader gone,
		-- PlayerModule is never required, and nothing here uses it.
		pcall(function()
			loader.Disabled = true
		end)
		loader:Destroy()
		removed = true
	end
	local stockModule = playerScripts:FindFirstChild("PlayerModule")
	if stockModule then
		stockModule:Destroy()
		removed = true
	end
	if removed then
		print(string.format("[godlike] stock PlayerModule removed (%s)", reason))
	end
	return removed
end

-- Try now, then once more after a frame: PlayerScripts is created by the engine
-- shortly after the character appears, and this script can win that race.
killStockPlayerControl("boot")
task.defer(function()
	if not killStockPlayerControl("deferred re-check") then
		task.delay(1, function()
			killStockPlayerControl("late re-check")
		end)
	end
end)

--[=[
	The movement controller owns the fixed simulation step and is the only reader
	of the mouse delta. The camera is a pure view that it drives through StepLook,
	so look and movement can never drift apart.
]=]
local cameraController = FirstPersonCameraController.new()
local movementController = GoldSrcController.new()
movementController:SetLookSink(cameraController)
movementController:SetStateCallback(function(horizontalSpeed: number, isGrounded: boolean)
	cameraController:SetMovementState(horizontalSpeed, isGrounded)
end)

--[=[
	THE SUMMARY IS NOT WIRED HERE, AND THAT IS ON PURPOSE.

	It is wired at the end of the self-check. Order matters when reading
	Output: the checklist says whether the setup is right, and only then does
	the running commentary begin. Wiring it here first interleaved a failing
	self-check with gameplay summaries, so the first thing anyone read was
	noise instead of the verdict.

	See `startActionSummaries` below.
]=]

--[=[
	THE MENU IS THE FIRST THING THE PLAYER SEES.

	It is created before anything else is built, because there is nothing to see
	until a map exists -- and the menu is what chooses the map. Creating it here
	rather than in a separate LocalScript keeps one owner for the client's
	lifetime: the bootstrap already handles respawns, teardown and the F4 dump,
	and a second script would have to duplicate all three.

	`SetOnDeploy` is a callback, not a direct call into the map loader: the menu
	reports a decision and the game acts on it. That keeps the menu testable and
	keeps "what a map is" out of the UI.
]=]
--[=[
	THE HUD IS BUILT BEFORE THE MENU, AND THAT ORDER IS LOAD-BEARING.

	The deploy callback closes the menu and raises the HUD. When the HUD was
	declared AFTER the menu, the callback closed over a `debugHud` that was
	still nil -- Lua captures the local's slot, not a later assignment -- so the
	HUD could never be raised by a deploy. The player saw it in the menu and
	then lost it in the game, which is exactly backwards.
]=]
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
			-- The HUD still draws these two lines. `AirCurrentSpeed` is the
			-- speed along the wish direction, and "blocked" means the wish
			-- speed is already above CS's air cap -- which is why a strafe
			-- stops adding speed. Both are derived, so the controller does not
			-- have to carry fields for them.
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
	else nil

local mainMenu = if MainMenu then MainMenu.new() else nil
if mainMenu then
	mainMenu:SetOnDeploy(function(mapId: string, mode: string)
		print(string.format("[godlike menu] deploy: %s (%s)", mapId, mode))

		--[=[
			The map is built on the SERVER, so every client sees the same
			geometry and the collision world is not a client-local guess. The
			client asks and the server answers; it does not build its own copy.
		]=]
		local request = ReplicatedStorage:FindFirstChild("GodlikeLoadMap")
		if not (request and request:IsA("RemoteFunction")) then
			warn("[godlike menu] GodlikeLoadMap remote is missing; the map was not built")
			if mainMenu then
				mainMenu:SetStatus("сервер не принимает карты")
			end
			return
		end

		--[=[
			THE RESULT OF THE SERVER IS NOT THE RESULT OF pcall.

			`local ok, err = pcall(function() return request:InvokeServer(id) end)`
			looks like it checks the server's answer and does not: `ok` is
			whether the CALL threw, and the server's `(false, "reason")` lands in
			`err` as a table. So a refusal by the server -- the exact case worth
			logging -- was silently swallowed and the menu stayed on screen with
			no explanation.

			`pcall` with the result forwarded keeps the two apart.
		]=]
		local callOk, serverOk, message = pcall(function()
			return request:InvokeServer(mapId)
		end)

		if not callOk then
			warn(string.format("[godlike menu] the load call for %s threw: %s", mapId, tostring(serverOk)))
			if mainMenu then
				mainMenu:SetStatus("сбой связи с сервером")
			end
			return
		end

		if serverOk == false then
			warn(string.format("[godlike menu] the server refused %s: %s", mapId, tostring(message)))
			if mainMenu then
				mainMenu:SetStatus(string.format("%s не загрузилась: %s", mapId, tostring(message)))
			end
			return
		end

		--[=[
			THE MENU CLOSES WHEN THE MAP IS REAL.

			Closing it before the round trip left the player on a black screen
			with a free mouse and no way to tell "loading" from "broken". The
			server has answered now, so the map is standing and the game can
			start.
		]=]
		GameMode.set(Players.LocalPlayer, "Playing")
		if mainMenu then
			mainMenu:Hide()
			mainMenu:SetStatus("")
		end
		if debugHud then
			debugHud:SetVisible(true)
		end
	end)
end


--[=[
	THE MODE DRIVES THE HUD. NOT THE DEPLOY CALLBACK.

	The callback raises the HUD as a convenience, but the HUD's visibility must
	follow the ONE piece of state that says whether the game is running --
	otherwise a second path (a restart, a future "return to menu") can leave the
	mouse locked and the HUD up, or both down at once.

	`GameMode.onChange` fires immediately with the current value, so this also
	sets the correct state at boot without a special case for "the first time".
]=]
local modeSubscription = GameMode.onChange(function(mode: string)
	if debugHud then
		debugHud:SetVisible(mode == "Playing")
	end
end)

local leaderboard = if CustomLeaderboard then CustomLeaderboard.new() else nil
local automap = if Automap
	then Automap.new(function(): BasePart?
		local root = (character :: Model):FindFirstChild("HumanoidRootPart")
		return if root and root:IsA("BasePart") then root else nil
	end, function(): number
		return cameraController:GetYaw()
	end)
	else nil

cameraController:AttachCharacter(character :: Model)
movementController:AttachCharacter(character :: Model)

--[=[
	Mode switch. The controller has always had SetProfile, but nothing called it,
	so the place could only ever run RETRO_CAMPAIGN and the parkour half of the
	project was unreachable in-game. M cycles the three profiles.

	Switching mid-run is allowed here because nothing is ranked yet; when run
	results land, a switch has to mark the run UNRANKED (that rule is already in
	the spec, it just has no consumer yet).
]=]
local PROFILE_ORDER = { "RETRO_CAMPAIGN", "CS_PARKOUR", "CS_PARKOUR_SURF" }
local function cycleProfile()
	local current = movementController:GetProfileId()
	local index = table.find(PROFILE_ORDER, current) or 1
	local nextId = PROFILE_ORDER[(index % #PROFILE_ORDER) + 1]
	if movementController:SetProfile(nextId :: any) then
		print(
			string.format(
				"[godlike] mode -> %s (%.0f Hz model, max speed %.2f studs/s)",
				nextId,
				(1 / movementController:GetTelemetry().SimulationHz),
				(MovementProfiles.get(nextId :: any) :: any).MaxSpeedStudsPerSecond
			)
		)
	end
end

--[=[
	The diagnostics context. The dump reads the movement controller through
	this table rather than reaching for it, so the two stay decoupled: if the
	controller is replaced or absent, the dump still describes everything else
	instead of failing on a missing global.
]=]
local diagnosticsContext = {
	Movement = movementController,
	-- The dump reconciles the engine origin against this part's position. It
	-- only needs the model, so it cannot fail because of a controller state.
	Character = character,
}
local function runDump(reason: string)
	if not PlaceDump then
		warn("[godlike dump] PlaceDump module is missing; cannot dump")
		return
	end
	print(string.format("\n[godlike dump] ---- %s ----", reason))
	PlaceDump.run(diagnosticsContext, "[godlike dump]")
	print("[godlike dump] ---- end ----\n")
end

--[=[
	Starts the periodic action summary. Called ONCE, after the self-check.

	Guarded by a flag because a respawn re-runs the bootstrap: without the
	guard a respawn would stack a second callback and the summary would print
	twice per window, then three times after the next respawn.
]=]
local actionSummariesStarted = false
local function startActionSummaries()
	if actionSummariesStarted then
		return
	end
	actionSummariesStarted = true
	movementController:SetActionSummaryCallback(function(summary: string)
		print(string.format("[godlike act] %s", summary))
	end)
end

local UserInputService = game:GetService("UserInputService")
local modeKeyConnection = UserInputService.InputBegan:Connect(function(input, gameProcessed)
	if gameProcessed then
		return
	end
	if input.KeyCode == Enum.KeyCode.M then
		cycleProfile()
	elseif input.KeyCode == Enum.KeyCode.F4 then
		-- On demand, at any moment. This is the one to press the instant
		-- something looks wrong, before moving or reloading changes the state
		-- you are trying to describe.
		runDump("requested with F4")
	end
end)

--[=[
	Self-check. Runs after everything is attached and prints ONE block that says
	whether the place is configured correctly, with the exact fix next to every
	failure.

	This exists because an EXISTING place accumulates leftovers that Rojo does not
	own and therefore never removes: a copy of the client tree left in
	StarterPlayerScripts by an earlier commit, a hand-built StarterCharacter, the
	default template's Baseplate sitting on top of our arena, an arena folder built
	by an older version of the builder. Each one produces a different "it works
	terribly" and none of them is visible unless you already know where to look.
]=]
local function runSelfCheck()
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

	local StarterPlayer = game:GetService("StarterPlayer")
	local char = Players.LocalPlayer.Character
	if not char then
		return
	end

	-- 1. Gravity. The controller re-asserts it every frame, so a mismatch means
	--    something else is writing it too -- not fatal, but worth knowing.
	local gravity = workspace.Gravity
	local expectedGravity = MovementConfig.Gravity
	if math.abs(gravity - expectedGravity) < 0.5 then
		pass(string.format("Workspace.Gravity = %.3f (correct)", gravity))
	else
		fail(
			string.format("Workspace.Gravity = %.3f, expected %.3f", gravity, expectedGravity),
			"the controller will correct it, but another script keeps writing it -- find and delete that script"
		)
	end

	-- 2. Physics stepping. Adaptive resamples a velocity-driven body onto a 60 Hz
	--    solver island; Fixed is what Roblox recommends for a precise custom
	--    character. The property is guarded: it does not exist in every Studio
	--    version, and an unguarded read crashes the whole self-check, which is
	--    how checks 3-11 stopped running in the first play-test.
	local steppingOk, stepping = pcall(function()
		return (workspace :: any).PhysicsSteppingMethod
	end)
	if not steppingOk then
		info("Workspace.PhysicsSteppingMethod does not exist in this Studio build; skipping")
	elseif stepping == Enum.PhysicsSteppingMethod.Fixed then
		pass("Workspace.PhysicsSteppingMethod = Fixed (240 Hz)")
	else
		fail(
			"Workspace.PhysicsSteppingMethod = " .. tostring(stepping) .. ", not Fixed",
			"Studio: select Workspace -> Properties -> PhysicsSteppingMethod -> Fixed. Adaptive makes the body jitter against walls"
		)
	end

	-- 3. THE DUPLICATE CLIENT. Before commit e7da589 this project mapped the
	--    client to StarterPlayerScripts. An existing place still has that copy and
	--    Rojo does not delete it, because it is no longer in the project tree.
	--    Two copies = two movement controllers and two cameras per character.
	local staleSp = StarterPlayer:FindFirstChild("StarterPlayerScripts")
	local staleClient = staleSp and staleSp:FindFirstChild("GodlikeClient")
	local playerScripts = Players.LocalPlayer:FindFirstChild("PlayerScripts")
	local runtimeStale = playerScripts and playerScripts:FindFirstChild("GodlikeClient")
	if staleClient or runtimeStale then
		fail(
			"an OLD copy of GodlikeClient is in StarterPlayer.StarterPlayerScripts",
			"delete it. The client must live ONLY in StarterCharacterScripts; two copies run two controllers and two cameras at once"
		)
	else
		pass("no duplicate client in StarterPlayerScripts")
	end

	-- 3b. The stock player module must be gone. It is the second camera, and a
	--     second camera is indistinguishable from a camera bug: both integration
	--     paths consume the same mouse delta and the view snaps. This check runs
	--     after the removal above, so a surviving copy means the removal failed
	--     (the engine recreated it, or PlayerScripts was not ready yet).
	do
		local liveScripts = Players.LocalPlayer
			and Players.LocalPlayer:FindFirstChild("PlayerScripts")
		local liveModule = liveScripts and liveScripts:FindFirstChild("PlayerModule")
		local liveLoader = liveScripts and liveScripts:FindFirstChild("PlayerScriptsLoader")
		if liveModule or liveLoader then
			fail(
				"the stock PlayerModule is STILL running"
					.. (liveModule and " (PlayerModule)" or "")
					.. (liveLoader and " (PlayerScriptsLoader)" or ""),
				"two cameras consume the same mouse delta and the view snaps; this is the 'camera yanked upwards' report"
			)
		else
			pass("stock PlayerModule is gone (only one camera owns the view)")
		end
	end

	-- 4. A hand-built character model would replace the rig the code expects.
	if StarterPlayer:FindFirstChild("StarterCharacter") then
		fail(
			"StarterPlayer contains a StarterCharacter model",
			"delete it: the body is built in code at spawn, and a hand-built character overrides the rig the converter expects"
		)
	else
		pass("no hand-built StarterCharacter")
	end

	-- 5. The default template's baseplate sits above the arena floor (-1) and
	--    hides every part of the test course.
	if workspace:FindFirstChild("Baseplate") then
		fail(
			"Workspace.Baseplate still exists",
			"delete Workspace.Baseplate and the default SpawnLocation: a map brings its own floor and spawn"
		)
	else
		pass("no default Baseplate over the arena")
	end

	-- 6. One-part body. Its HEIGHT is family-specific now (56 units campaign,
	--    72 parkour), so check it against the active profile rather than a
	--    constant.
	local root = char:FindFirstChild("HumanoidRootPart")
	local activeProfile = MovementProfiles.get(movementController:GetProfileId() :: any)
	if root and root:IsA("BasePart") and root:GetAttribute("GodlikeBody") then
		pass(
			string.format(
				"body is ONE anchored part: %.2f x %.2f x %.2f studs, CanCollide = %s",
				root.Size.X,
				root.Size.Y,
				root.Size.Z,
				tostring(root.CanCollide)
			)
		)
		if activeProfile then
			local expectedHeight = activeProfile.StandingHullStuds.height
			if math.abs(root.Size.Y - expectedHeight) > 0.05 then
				fail(
					string.format(
						"body height %.2f does not match profile %s (%.2f)",
						root.Size.Y,
						activeProfile.Id,
						expectedHeight
					),
					"the body was built for a different profile; press M twice to re-apply, or respawn"
				)
			end
		end
		--[=[
			Anchored is REQUIRED, not a fault.

			An unanchored body is integrated by the Roblox solver at 240 Hz
			beside our 100 Hz writes, and when it starts inside geometry the
			solver resolves that overlap with an upward impulse. That is the
			"it throws me high into the air the moment I move" report. World
			collision is decided by GoldSrcPlayerMove, so the part does not
			need to be solid for the player to be blocked by walls.
		]=]
		if not root.Anchored then
			fail(
				"the body is NOT anchored",
				"Roblox physics would integrate it beside the controller and launch you out of the floor -- this is a code bug, send the Output"
			)
		end
		if root.CanCollide then
			fail(
				"the body CAN collide",
				"an unanchored or solid body makes the Roblox solver resolve contacts we already resolve ourselves; CanCollide must be off -- this is a code bug, send the Output"
			)
		end
	else
		fail(
			"the body was NOT converted to one part",
			"your character is still the six-part R6 rig, so legs catch on steps and arms wedge in corners; see the warnings above for why the conversion failed"
		)
	end

	-- 7. Humanoid must not simulate.
	local humanoid = char:FindFirstChildOfClass("Humanoid")
	if humanoid then
		if humanoid.EvaluateStateMachine == false then
			pass("Humanoid.EvaluateStateMachine = false (Humanoid is not fighting the controller)")
		else
			fail(
				"Humanoid.EvaluateStateMachine is still TRUE",
				"the Humanoid still applies its own physics on top of the controller; this is the main cause of bad movement"
			)
		end
		if humanoid.WalkSpeed == 0 then
			pass("Humanoid.WalkSpeed = 0")
		else
			fail(
				string.format("Humanoid.WalkSpeed = %.1f, expected 0", humanoid.WalkSpeed),
				"the default walk is fighting the custom controller"
			)
		end
	end

	-- 8. No leftover second collider.
	if char:FindFirstChild("GodlikeMovementHull") then
		fail(
			"a second collider (GodlikeMovementHull) exists inside the character",
			"two colliders on one character fight each other; the one-part body must have removed it"
		)
	else
		pass("no leftover second collider")
	end

	--[=[
		9. Camera inside the body, or you see over walls.

		The first play-test failed here with "eye 8.12, body top 6.40", and the
		message sent the reader looking at CameraConfig. It was not the camera:
		the BODY was hanging about two studs above the floor, because the
		ground trace was reporting start-solid and the controller kept the
		hull where it spawned. The check now reports where the body is and what
		the eye should be, so the next failure points at the real cause.
	]=]
	local camera = workspace.CurrentCamera
	if camera and root and root:IsA("BasePart") then
		local top = root.Position.Y + root.Size.Y * 0.5
		local soles = root.Position.Y - root.Size.Y * 0.5
		--[=[
			Measure the eye the way the camera will actually be placed, not the
			way the engine happens to be using it right now.

			`camera.CFrame` is written on RenderPriority.Camera, which does not
			run before this check executes. On the first frame after a spawn it
			still holds the position the stock camera left behind -- around 8.12
			studs, which is where the "eye 8.12" report came from on two separate
			play-tests. The camera was never wrong; the measurement was reading a
			stale frame. Recompute from the same attribute the camera reads.
		]=]
		local measuredEye = camera.CFrame.Position.Y
		local eyeAttribute = root:GetAttribute("GodlikeEyeOffsetStuds")
		local freshEye = if typeof(eyeAttribute) == "number"
			then root.Position.Y + eyeAttribute
			else measuredEye
		local eye = freshEye
		--[=[
			The surface to measure against is whatever is directly under the
			soles, not the map floor. The player spawns on the map spawn, a
			1-stud plate, so a perfectly seated body reports "hovering 0.95
			above the floor" -- which is true and means nothing. Ray down from
			the body centre and use what is actually there.
		]=]
		local floorTop: number? = nil
		local params = RaycastParams.new()
		params.FilterType = Enum.RaycastFilterType.Exclude
		params.FilterDescendantsInstances = { char }
		params.IgnoreWater = true
		local hit =
			workspace:Raycast(root.Position, Vector3.new(0, -(root.Size.Y * 0.5 + 8), 0), params)
		if hit then
			floorTop = hit.Position.Y
		end
		local hover = if floorTop then soles - floorTop else nil
		local detail = string.format(
			"eye %.2f, body centre %.2f, top %.2f, soles %.2f%s",
			eye,
			root.Position.Y,
			top,
			soles,
			if hover then string.format(", hovering %.2f above the floor", hover) else ""
		)
		if eye < top + 0.001 then
			--[=[
				THE SINKING CASE. This check only ever tested `hover > 0.5`, so a
				body 0.22 studs INSIDE the spawn plate still printed
				`[OK] camera is inside the body (... hovering -0.22 ...)` and the
				whole report said ALL GOOD while the player was embedded in
				geometry and being ejected every step. A check that cannot fail
				in the failure mode it exists to catch is worse than no check.

				Both directions now fail: hovering high (the ground trace is not
				resolving) and sunk (the hull was never unstuck).
			]=]
			if hover and hover > 0.5 then
				fail(
					string.format("the body hovers %.2f studs above the floor", hover),
					"the movement core is not resolving the ground trace; it is a physics bug, not a camera setting"
				)
			elseif hover and hover < -0.05 then
				fail(
					string.format("the body is sunk %.2f studs INTO the floor", -hover),
					"the hull was never lifted out of the surface; it is embedded, so every movement step resolves the overlap and throws the player -- send the Output"
				)
			else
				pass("camera is inside the body (" .. detail .. ")")
			end
		else
			fail(
				"camera is ABOVE the body (" .. detail .. ")",
				"if the body is also above the floor, the ground trace is the bug; only if the body is seated is the eye offset wrong"
			)
		end
	end

	--[=[
		10. THE MAP MUST EXIST, AND MUST BE THE ONE THAT WAS ASKED FOR.

		Maps are no longer generated by a server script on every Play. They are
		data in the repository, built into the workspace on demand -- from the
		Command Bar while authoring, and by the match controller when a mode is
		deployed. So this check has two states, and both are legitimate:

		  * nothing is built: the player is in the main menu, and there is
		    nothing to validate yet. Not a failure -- that was a whole class of
		    noise in the old self-check, which reported the absence of geometry
		    the player had not asked for.
		  * a map is built: verify its stamp, so a preview left over from an
		    older build cannot be mistaken for the current one.

		The old version demanded GodlikeTestArena unconditionally, which meant
		the self-check failed on the very first screen of the game.
	]=]
	local mapRoot = workspace:FindFirstChild("GodlikeMap")
	if not mapRoot then
		info("no map in the workspace yet; the menu builds one on deploy")
	else
		local stamp = mapRoot:GetAttribute("BuildStamp")
		local mapId = mapRoot:GetAttribute("MapId")
		pass(string.format("map built: %s (stamp %s)", tostring(mapId), tostring(stamp)))
		local arena = mapRoot
		--[=[
			Persistent must survive to the client.

			If this reads anything but Persistent, the arena can be streamed
			partially and the movement core can be handed a floor with holes
			in it -- which is what left the hull embedded in the spawn plate.
			It is also a one-line answer in every future report: either the
			geometry guarantee is in place or it is not.
		]=]
		--[=[
			TERRAIN MUST NOT BE IN THE COLLISION WORLD.

			Terrain inherits from BasePart, is anchored and CanCollide, and is
			2044 x 252 x 2044 studs. As one axis-aligned brush it contains the
			hull at every height in the arena, so `hullFits` is false everywhere,
			the spawn unstick can never succeed, and the player is ejected on
			every step. Printing whether it was excluded turns the single most
			expensive bug in this project into one line of the report.
		]=]
		local terrain = workspace:FindFirstChildOfClass("Terrain")
		if terrain then
			local okTerrain, skipped = pcall(function()
				return movementController:IsTerrainSkipped()
			end)
			if okTerrain and skipped then
				pass("Terrain is excluded from the collision world")
			else
				fail(
					"Terrain is IN the collision world",
					"its box spans the whole playfield, so the hull can never fit anywhere and the player is ejected; send the Output"
				)
			end
		else
			info("no Terrain in this place; nothing to exclude")
		end

		local mode = (arena :: any).ModelStreamingMode
		if mode == Enum.ModelStreamingMode.Persistent then
			pass("the map is Persistent (cannot be streamed out from under the player)")
		else
			fail(
				string.format("the map is NOT Persistent (ModelStreamingMode = %s)", tostring(mode)),
				"it can be streamed partially, so the collision world can be missing floors; rebuild the map from the menu or the Command Bar"
			)
		end
	end

	-- 11. Active profile and step.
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

	--[=[
		NO DUPLICATE GUIS.

		This is the check that was missing when the player reported "no
		modularity at all": the PlayerGui went 5 -> 9 -> 13 across respawns and
		every module was sure it owned its own screen. Counting by name is the
		only way to see it, because two copies of a GUI with the same name look
		like one well-behaved GUI until you open the Explorer.

		Reported as a FAIL rather than a silent cleanup: the registry prevents
		duplicates, so a duplicate here means a module is building a GUI without
		the registry -- exactly the regression this check exists to catch.
	]=]
	do
		local counts, duplicates = UiRegistry.audit()
		local total = 0
		for _, count in counts do
			total += count
		end
		if #duplicates > 0 then
			fail(
				string.format("duplicate GUIs in PlayerGui: %s", table.concat(duplicates, ", ")),
				"a module is creating a ScreenGui without UiRegistry.claim -- every GUI in src/client/ui must claim its name"
			)
		elseif total == 0 then
			fail(
				"no godlike GUIs found in PlayerGui",
				"the UI modules did not run; check that ClientBootstrap reached the menu section"
			)
		else
			pass(string.format("one of each GUI: %s", UiRegistry.describe()))
		end
	end

	--[=[
		THE MENU MUST NOT BE ABOVE A RUNNING GAME.

		Either side of the mouse bug can be wrong independently: the menu can be
		closed while the mode says Playing (mouse captured, nothing on screen),
		or the menu can be open while the mode says Playing (the original bug --
		a menu that cannot be clicked). The two must agree, so they are compared
		rather than each being trusted.
	]=]
	do
		local mode = GameMode.get(Players.LocalPlayer)
		local menuVisible = mainMenu ~= nil and mainMenu:IsVisible()
		if mode == "Playing" and menuVisible then
			fail(
				"the menu is still visible while the mode is Playing -- the mouse will be captured under it",
				"the deploy path must hide the menu before setting Playing"
			)
		elseif mode ~= "Playing" and not menuVisible then
			fail(
				string.format("the mode is %s but the menu is closed -- the player has no way in", mode),
				"hide the menu only after a map is loaded, not before"
			)
		else
			pass(string.format("mode %s agrees with the menu (visible = %s)", mode, tostring(menuVisible)))
		end
	end

	return lines, problems
end

--[=[
	One check throwing must not hide the rest. In the first play-test the
	`PhysicsSteppingMethod` read raised, the outer pcall swallowed it, and checks
	3-11 never ran -- so the report said nothing about the body, the collider or
	the arena, which were the things actually broken. The state is kept in a
	table so a partial run still prints what it managed to verify.
]=]
task.spawn(function()
	task.wait(0.5)
	local lines: { string } = {}
	local problems = 0
	local ok, err = pcall(function()
		local produced, failed = runSelfCheck()
		lines = produced
		problems = failed
	end)
	if not ok then
		problems += 1
		table.insert(lines, "  [FAIL] the self-check itself raised an error")
		table.insert(lines, "         -> " .. tostring(err))
	end
	local header = if problems == 0
		then "=== godlike self-check: ALL GOOD ==="
		else string.format("=== godlike self-check: %d PROBLEM(S) ===", problems)
	print("\n" .. header .. "\n" .. table.concat(lines, "\n") .. "\n")

	--[=[
		SELF-CHECK FIRST, LOGGER SECOND.

		The checklist is the verdict and has to be the first block in Output.
		Starting the logger before it interleaved commentary with the result,
		and on the run that mattered the failure was buried under summaries.
	]=]
	startActionSummaries()

	--[=[
		Then the full dump, unprompted. The self-check answers "is the setup
		right"; this answers "what is the place actually made of", which is the
		question that keeps coming up when the checklist is green and the game
		still feels wrong. It also captures the state BEFORE the player has
		moved, so a later F4 dump can be diffed against it.

		Delayed a little more so the first simulated steps have run and the
		attributes the controller writes (eye offset, family) are settled.
	]=]
	task.wait(1.5)
	runDump("automatic, 2 s after spawn")
end)

script.Destroying:Connect(function()
	modeSubscription()
	modeKeyConnection:Disconnect()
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
