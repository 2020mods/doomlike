--!strict

--[=[

	THE RUN HUD SERVICE: SPEED, JUMPS, CHECKPOINTS.

	This is the piece the user asked for, in the shape of a CS 1.6 KZ/bhop
	server rather than a mobile game: the four numbers a player watches, and
	the checkpoint that sends them back instead of restarting the map.

	WHAT IT OWNS

	  * the speedometer reading, fed from the movement telemetry every frame;
	  * the respawn: noticing that the player fell, asking the server to put
	    the body back on the checkpoint they reached;
	  * the widget that draws all of it.

	WHAT IT DOES NOT OWN

	The clock. `Run` owns the run and its splits, and the checkpoint stages
	are a different thing from the zone splits even though both are boxes in
	the map: a zone tells you how fast you did a section, a checkpoint tells
	you where you come back to. They are counted separately on purpose --
	merging them would mean a map has to place its zones at its checkpoints,
	which is a constraint no map author asked for.

	WHY THE FALL TEST IS NOT A X`Touched` HANDLER.

	The body is one anchored part whose collisions the movement core resolves;
	the fourth play test's dump showed `colliding parts: 0`. Anything built on
	`Touched` would never fire. So a fall is a POSITION test, the same way
	zones and the finish are, and it is why this service and `Run` both exist
	as position readers rather than event listeners.

	WHY THE RESPAWN GOES THROUGH THE SERVER.

	The teleport is authoritative, like every other move in the place: the
	client asks, the server moves the body, the client is told where it went.
	A client that moved itself would be snapped back by replication, and every
	desync in a multiplayer game starts there.

]=]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local MapDefs = require(Shared:WaitForChild("maps"):WaitForChild("MapDefs"))
local Checkpoints = require(Shared:WaitForChild("maps"):WaitForChild("Checkpoints"))
local Speedometer = require(Shared:WaitForChild("maps"):WaitForChild("Speedometer"))
local ScaleConfig = require(Shared:WaitForChild("config"):WaitForChild("ScaleConfig"))

local Speed = {
	Name = "Speed",
	Dependencies = { "GameMode", "Movement", "RunHudPanel" },
}

-- Twenty times a second, like the zone test. A fall is not a pixel-accurate
-- moment; the player is in free fall for a good fraction of a second and the
-- test only has to catch it before they would have hit the floor of the world.
local DETECT_PERIOD = 0.05

local gameMode: any = nil
local movement: any = nil
local widget: any = nil

local reading: Speedometer.Reading = Speedometer.new()
local run: Checkpoints.Run = Checkpoints.newRun()
local window: { number } = {}

local mapId = ""
local accumulator = 0
local connection: RBXScriptConnection? = nil
local teleports = 0
local lastRespawnAt = 0
local lastJumpsTotal = 0

--- The map the player is in, or nil.
local function currentMap(): any
	if mapId == "" then
		return nil
	end
	return MapDefs.get(mapId)
end

--- The body's centre and the soles, in studs.
local function bodyOf(): (Vector3?, number)
	local character = Players.LocalPlayer.Character
	if not character then
		return nil, 0
	end
	local root = character:FindFirstChild("HumanoidRootPart")
	if not root or not root:IsA("BasePart") then
		return nil, 0
	end
	return root.Position, root.Size.Y
end

--[=[

	THE RESPAWN.

	Two decisions live here and nowhere else:

	  * WHICH point. The stage the player reached, or -- on a map with no
	    checkpoints at all -- the map's Spawnpoint. A map that was built
	    without checkpoints is still playable, it just costs the whole run,
	    and saying that is better than refusing to respawn.
	  * WHEN. Not twice in a row for the same fall: the body takes a few
	    frames to arrive, and during those frames the feet are still below
	    the floor. A second respawn in that window would count twice in the
	    stats and stamp a second message over the first.

]=]

--[=[
	WHAT A RESPAWN WOULD COST, COMPUTED BEFORE IT IS ASKED FOR.

	The first version assigned the new run state and only then asked the
	server. A refused respawn -- no remote, a point outside the map, a ping
	that timed out -- therefore left the clock rewound and the respawn count
	raised for a move that never happened: the player stayed where they fell
	and had lost their time. Nothing moved them back, because they were
	already at the bottom.

	So the cost is computed, the server is asked, and only an accepted answer
	commits it. A function rather than an inline block because the fallback
	branches (no checkpoints, before the first one) are the ones that are
	easy to get wrong and impossible to notice.
]=]

---@return { Target: Vector3, Run: Checkpoints.Run, Where: string }?
local function respawnPlan(map: any, now: number): any
	local point = Checkpoints.find(map.Checkpoints, run.Stage)
	if point then
		return {
			Target = point.Respawn,
			Run = Checkpoints.respawn(run, map.Checkpoints, now),
			Where = point.Id,
		}
	end
	if #map.Checkpoints == 0 then
		-- No stages: the whole map is one run and a fall costs all of it.
		return { Target = map.Spawn.Position, Run = Checkpoints.newRun(), Where = "start" }
	end
	--[=[
		CHECKPOINTS BUT NOT THE FIRST ONE YET.

		The player fell before reaching any marker. Sending them to the start
		is right, and the run is NOT restarted: they have not earned a stage,
		so there is nothing to rewind to, and the clock from the Spawnpoint is
		the honest one. Restarting here would silently give them a fresh run
		for a fall that cost them nothing.
	]=]
	return { Target = map.Spawn.Position, Run = run, Where = "start" }
end

local function respawn(map: any): boolean
	local now = os.clock()
	if now - lastRespawnAt < 1 then
		return false
	end

	local plan = respawnPlan(map, now)
	if not plan then
		return false
	end

	local remote = ReplicatedStorage:FindFirstChild("GodlikeRestartAt")
	if not (remote and remote:IsA("RemoteFunction")) then
		warn("[godlike run] no GodlikeRestartAt remote: the checkpoint cannot move the body")
		return false
	end

	local callOk, serverOk, message = pcall(function()
		return remote:InvokeServer(plan.Target)
	end)
	if not callOk or serverOk ~= true then
		warn(string.format("[godlike run] respawn refused: %s", tostring(if callOk then message else serverOk)))
		return false
	end

	--[=[
		COMMITTED, NOW THAT THE SERVER HAS SAID YES.

		The commit order matters. The run state goes first, so the note below
		reports the count AFTER this respawn; the body follows, and the
		controller is told the same destination because it integrates its own
		position and would otherwise undo the server's move on the next step.
	]=]
	run = plan.Run
	lastRespawnAt = now
	teleports += 1
	movement.teleportTo(plan.Target)

	if widget then
		widget:Note(Speedometer.respawnMessage(plan.Where, run.Respawns))
	end
	return true
end

function Speed.Init(_self: any, manager: any)
	gameMode = manager:get("GameMode")
	movement = manager:get("Movement")
	widget = manager:get("RunHudPanel").new()
	widget:SetRanked(true, 0)
end

function Speed.Start(_self: any, _manager: any)
	connection = RunService.Heartbeat:Connect(function(dt: number)
		if not widget then
			return
		end

		local player = Players.LocalPlayer
		if not gameMode.isPlaying(player) then
			if widget:IsVisible() then
				widget:SetVisible(false)
			end
			return
		end

		local map = currentMap()
		local position, bodyHeight = bodyOf()
		if not map or not position then
			if widget:IsVisible() then
				widget:SetVisible(false)
			end
			return
		end

		if not widget:IsVisible() then
			widget:SetVisible(true)
		end

		--[=[
			SPEED, FROM THE ENGINE'S OWN NUMBER.

			Telemetry reports `HorizontalSpeedQuakeUnits`, which is already the
			engine's units, so the HUD and the physics cannot disagree about
			what 250 means. Converting studs here would put a second copy of the
			scale in the UI, which is how the two started disagreeing before.
		]=]
		local telemetry = movement.controller() and movement.controller():GetTelemetry()
		if telemetry then
			reading = Speedometer.sample(reading, telemetry.HorizontalSpeedQuakeUnits)
			window = Speedometer.pushWindow(window, telemetry.HorizontalSpeedQuakeUnits)

			--[=[
				A JUMP THAT THE ENGINE APPLIED, COUNTED ONCE.

				`JumpsTotal` is monotonic in the movement core: it counts the
				step's own `events.jumped` and never resets. The difference from
				the last read is therefore exactly the jumps that happened since
				-- zero on most frames, one on a jump, and more only if the frame
				rate fell far enough to skip several.

				`JumpsThisAirborne` is deliberately NOT used: it clears on the
				ground, so a perfect bhop chain reads 0, 1, 0, 1 and a detector
				built on it would count half the jumps and lose the chain.
			]=]
			local jumpDelta = math.max(0, telemetry.JumpsTotal - lastJumpsTotal)
			lastJumpsTotal = telemetry.JumpsTotal
			for _ = 1, jumpDelta do
				reading = Speedometer.jump(reading, telemetry.HorizontalSpeedQuakeUnits, telemetry.LandedTicksAgo)
			end
		end

		accumulator += dt
		if accumulator < DETECT_PERIOD then
			widget:Set(reading)
			return
		end
		accumulator = 0

		--[=[
			THE FEET, NOT THE ROOT, AND THE ROOT IS WHAT THE STAGE TEST USES.

			`feet` is the root minus half the hull, in studs, because a floor
			and a kill plane are surfaces and the position is a centre.

			`Checkpoints.stageAt` is given the ROOT position, because a
			checkpoint is a box the body is meant to be inside, and the box was
			placed in the map to contain a body.
		]=]
		local feet = position.Y - bodyHeight * 0.5
		local now = os.clock()
		local stageBefore = run.Stage
		local previousRespawns = run.Respawns
		run = Checkpoints.apply(run, map.Checkpoints, position, now)

		if stageBefore ~= "" and stageBefore ~= run.Stage and widget then
			widget:Note(string.format("%s  %s", run.Stage, Checkpoints.total(run, now)))
		end

		--[=[
			THE FALL IS TESTED BEFORE THE STAGE IS READ AGAIN.

			A player who falls is usually not inside the checkpoint box, so
			`stageAt` returns "" and `apply` leaves the stage alone. The test
			therefore has to use the stage the player HAS -- which is `run.Stage`
			after `apply`, and the fall test reads the floor of that stage. It
			is deliberately not the stage they are standing in: standing in
			nothing is what falling means.
		]=]
		if Checkpoints.fell(map.Checkpoints, run.Stage, feet) or feet < map.FallY then
			respawn(map)
		end

		--[=[
			THE RESPAWN IS COUNTED ON THE HUD, WHERE THE PLAYER SEES IT HAPPEN.

			One-shot: `Respawns` only changes on an accepted respawn, and the
			note above the numbers is the same moment. A player who fell three
			times should be able to look down and see three, because "am I
			still ranked" is the question the count answers.
		]=]
		if widget and run.Respawns ~= previousRespawns then
			widget:SetRanked(Checkpoints.ranked(run), run.Respawns)
		end
		

		widget:Set(reading)
	end)
end

--- A deploy was confirmed: a new run starts at this map.
---@param id string
function Speed.enterMap(id: string)
	mapId = id
	run = Checkpoints.newRun()
	reading = Speedometer.new()
	window = {}
	accumulator = 0
	teleports = 0
	lastRespawnAt = 0
	lastJumpsTotal = 0
end

--- Left to the menu: forget the run and the reading.
function Speed.leave()
	mapId = ""
	run = Checkpoints.newRun()
	reading = Speedometer.new()
	window = {}
	lastJumpsTotal = 0
	if widget then
		widget:SetVisible(false)
	end
end

function Speed.Stop(_self: any, _manager: any)
	if connection then
		connection:Disconnect()
		connection = nil
	end
	if widget then
		widget:Destroy()
		widget = nil
	end
end

function Speed.Debug(_self: any, _manager: any): { [string]: any }
	return {
		map = if mapId ~= "" then mapId else "(none)",
		stage = if run.Stage ~= "" then run.Stage else "(none)",
		respawns = run.Respawns,
		ranked = Checkpoints.ranked(run),
		speed = string.format("%.1f", reading.Speed),
		peak = string.format("%.1f", reading.Peak),
		jumps = reading.Jumps,
		teleports = teleports,
	}
end

--- The map this service is counting, or "" before a deploy. The game menu's
--- map tab reads it: the tab is asked to draw "what am I running".
function Speed.currentMap(): string
	return mapId
end

--- The live checkpoint state, for the dump.
function Speed.runState(): any
	return run
end

--- The live speedometer reading, for the dump and the tests.
function Speed.reading_(): Speedometer.Reading
	return reading
end

return Speed
