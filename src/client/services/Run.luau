--!strict

--[=[
	THE RUN, ON THE CLIENT.

	Owns four things and nothing else:

	  * which zone the player is standing in -- tested against the map's
	    Zone01..Zone99 parts;
	  * the clock, through RunCore, which is pure and tested offline;
	  * the timer on screen, which draws what RunCore says;
	  * R, which asks the server to put the body back and starts a new clock.

	WHY A POSITION TEST AND NOT `Touched`.

	`Touched` fires when two parts' surfaces touch, and it never fires for a
	zone the player is standing inside when that zone has CanCollide and
	CanTouch off -- which a walk-through zone must have, or it is a wall. The
	character here is a single anchored body with collision handled by the
	movement core; the fourth play-test's dump showed `colliding parts: 0`, so
	anything built on `Touched` would have been silent forever.

	A position test is also what was asked for in words: a box stretched over a
	section, and an answer to "is the player in it". A point against a box is
	exactly that.

	WHY ONE POINT AND NOT THE BODY'S BOX.

	Two adjacent zones meet. A body-sized test contains the player in both on
	the frame they straddle the seam, and "which split closed" then depends on
	the order the zones happen to be in. The root's position is one point and
	can only be inside one zone.

	WHY THE SERVER IS NOT ASKED WHICH ZONE.

	Workspace replicates, so the client already has every zone's position and
	size. A round trip per test would make the timer lag its own stopwatch by
	the player's ping. The server hears about the run once, at the finish.
]=]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local RunCore = require(Shared:WaitForChild("maps"):WaitForChild("RunCore"))
local MapDefs = require(Shared:WaitForChild("maps"):WaitForChild("MapDefs"))
local ZoneTest = require(Shared:WaitForChild("maps"):WaitForChild("ZoneTest"))
local Checkpoints = require(Shared:WaitForChild("maps"):WaitForChild("Checkpoints"))

local Run = {
	Name = "Run",
	Dependencies = { "GameMode", "Movement", "TimerPanel", "Speed" },
}

--[=[
	20 Hz. A sprint at 320 studs/s covers 16 studs per test, which is under the
	smallest sensible zone dimension and far under the width of a zone a person
	bothers to stretch. Cheaper than a frame-by-frame test and exact enough that
	a boundary crossing is never missed by more than one test.
]=]
local DETECT_PERIOD = 0.05

local state: any = RunCore.new()
local mapId = ""
local timer: any = nil
local speed: any = nil
local gameMode: any = nil
local movement: any = nil
local accumulator = 0
-- Has the player stood OFF the Endpoint since the last finish? See the block
-- in the heartbeat for why this is an edge and not a level.
local leftPlate = true
local connection: RBXScriptConnection? = nil
local restartConnection: RBXScriptConnection? = nil

--[=[
	THE GEOMETRY TESTS LIVE IN ZoneTest.

	They were two loops in this file, which meant they could only be exercised
	by running the whole client. They are arithmetic on numbers, so they are a
	module that takes numbers and returns an answer, and the awkward cases --
	touching zones, a point exactly on an edge -- are in the offline suite.
]=]
local function zoneAt(map: any, position: Vector3): string
	return ZoneTest.zoneAt(map.Zones, position)
end

--[=[
	IS THE PLAYER STANDING ON THE ENDPOINT?

	This takes the body's CENTRE and converts to its feet, because that is
	the whole bug: the old code asked `ZoneTest.atEnd` whether the middle of
	the body was inside a knee-high slab, and it never was. The Endpoint in
	MAP01 is 0.9 x 1 x 0.9 with its top at 2.4; the root centre of a body
	standing on it is at 5.127. Two and a half studs of clear air between
	the test point and the thing being tested, so the run could not finish.

	The conversion is in ZoneTest so the offline suite can cover it, and so
	that a zone and a plate are entered by the same point.
]=]
---@param map any
---@param rootPosition Vector3 the body's centre, not its feet
---@param bodyHeight number the root part's Size.Y
---@return boolean
local function atEnd(map: any, rootPosition: Vector3, bodyHeight: number): boolean
	return ZoneTest.onPlate(map.End, map.EndSize, ZoneTest.feetOf(rootPosition, bodyHeight))
end

--- Start a fresh clock for `id`.
---@param id string
local function beginRun(id: string)
	mapId = id
	state = RunCore.forMap(id)
	accumulator = 0
	if timer then
		timer:SetTotal(RunCore.format(0))
		timer:SetSplits({})
	end
end

function Run.Init(_self: any, manager: any)
	gameMode = manager:get("GameMode")
	movement = manager:get("Movement")
	-- The checkpoint state, for the ranked flag on finish. Resolved once here
	-- rather than per finish: `manager:get` in the frame loop was how an
	-- earlier version of this file ended up looking up a service a thousand
	-- times a second.
	speed = manager:get("Speed")
	timer = manager:get("TimerPanel").new()
end

function Run.Start(_self: any, _manager: any)
	restartConnection = UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
		if processed then
			return
		end
		--[=[
			R IS REFUSED WHILE A SCREEN HAS THE CURSOR.

			The game menu on the tilde and the roster on Tab both release the
			mouse, and a player reading a page is not asking to restart their
			run. The check is the same one the panels use: a focused text box
			has already eaten the input, and a released cursor means a screen.

			It is deliberately NOT a check on the panels themselves -- that
			would be three dependencies for one key. The cursor is one fact and
			both screens set it for the same reason.
		]=]
		if input.KeyCode == Enum.KeyCode.R and state.Phase ~= "idle" then
			if UserInputService.MouseBehavior ~= Enum.MouseBehavior.LockCenter then
				return
			end
			Run.restart()
		end
	end)

	connection = RunService.Heartbeat:Connect(function(dt: number)
		if not timer then
			return
		end

		--[=[
			NO TIMER BEFORE THE MAP STARTS.

			The menu is the front door, and a stopwatch on it reads as "the
			game is already running" beside a map that has not been chosen.
			GameMode is the same gate the HUD uses.
		]=]
		if not gameMode.isPlaying(Players.LocalPlayer) then
			if timer:IsVisible() then
				timer:SetVisible(false)
			end
			return
		end

		local player = Players.LocalPlayer
		local character = player.Character
		local root = if character then character:FindFirstChild("HumanoidRootPart") else nil
		if not (root and root:IsA("BasePart")) then
			return
		end

		--[=[
			THE MAP IS LOOKED UP EVERY FRAME, NOT CACHED.

			The entry comes from MapDefs, which the menu rebuilds from
			Workspace. Caching a copy here would mean drawing splits from a map
			that was renamed or moved ten minutes ago.
		]=]
		local map = if mapId ~= "" then MapDefs.get(mapId) else nil
		if not map then
			if timer:IsVisible() then
				timer:SetVisible(false)
			end
			return
		end

		if not timer:IsVisible() then
			timer:SetVisible(true)
		end

		local now = os.clock()

		accumulator += dt
		if accumulator >= DETECT_PERIOD then
			accumulator = 0

			-- The same feet the plate test uses. root.Size.Y is the hull, so
			-- this needs no character-dimension table to stay in sync.
			local onEnd = atEnd(map, root.Position, root.Size.Y)

			--[=[
				THE PLATE IS AN EDGE, NOT A LEVEL.

				Two failures come from treating "standing in the Endpoint box"
				as "finish the run" every 50 ms:

				  * the body is still on the plate while the restart teleport
				    is in flight, so a new run finishes instantly and again,
				    and again, until the move lands;
				  * after the teleport the player is back at the Spawnpoint,
				    which is fine -- but a map whose Spawnpoint overlaps its
				    Endpoint would be unplayable with no message.

				So a finish requires having LEFT the plate since the last one.
				`onPlate` remembers the previous test's answer; the first
				finish after arriving is the one that counts, and the flag is
				cleared by standing off the plate, which a teleport to the
				Spawnpoint does immediately.
			]=]
			if not onEnd then
				leftPlate = true
			end

			if state.Phase ~= "finished" and onEnd and leftPlate then
				local finished
				state, finished = RunCore.finish(state, now)
				if finished then
					local seconds = RunCore.totalSeconds(state, now)
					timer:Flash()
					print(string.format("[godlike run] %s finished in %s", mapId, RunCore.format(seconds)))

					local remote = ReplicatedStorage:FindFirstChild("GodlikeRemotes")
						and ReplicatedStorage.GodlikeRemotes:FindFirstChild("GodlikeFinishRun")
					if remote and remote:IsA("RemoteEvent") then
						--[=[
							THE FIFTH ARGUMENT IS THE RANK, AND IT IS THE RUN'S OWN
							CHECKPOINT STATE THAT ANSWERS IT.

							`Run` owns the zones and the clock; `Speed` owns the
							checkpoint state, and a respawn makes the run unranked.
							Asking the checkpoint reducer rather than counting here
							keeps one owner of "did this run use a checkpoint" --
							two counters is how they would end up disagreeing.
						]=]
						local ranked = Run.isRanked()
						remote:FireServer(mapId, seconds, state.Splits, ranked)
					end

					--[=[
						AND STRAIGHT BACK TO THE START.

						Finishing is not the end of the session: the player
						wants the time, then wants to run it again. `restart`
						asks the server to put the body on the Spawnpoint and
						starts a fresh clock, so the next thing they see is the
						start of the map rather than a stopped timer and no
						instruction.
					]=]
					leftPlate = false
					Run.restart()
				end
			elseif state.Phase ~= "finished" then
				local zone = zoneAt(map, root.Position)
				if zone ~= "" then
					local changed
					state, changed = RunCore.enterZone(state, zone, now)
					if changed then
						print(string.format(
							"[godlike run] %s -> %s at %s",
							mapId,
							zone,
							RunCore.format(RunCore.totalSeconds(state, now))
						))
					end
				end
			end
		end

		local elapsed = RunCore.totalSeconds(state, now)
		timer:SetTotal(if state.Phase == "finished" then "FINISHED" else RunCore.format(elapsed))
		timer:SetSplits(RunCore.lines(state, now))

		--[=[
			THE BAR UNDER THE CLOCK IS "HOW MUCH OF MY BEST RUN IS GONE".

			It needs a reference, and the only reference the client has is the
			best time the server wrote to the player. With no best time there is
			nothing to compare against, so the bar stays empty rather than
			filling against an invented number -- an empty bar on the first
			attempt is honest, and a bar that fills against a guess is not.
		]=]
		local player = Players.LocalPlayer
		local best = if player and mapId then player:GetAttribute("GodlikeBest_" .. mapId) else nil
		if type(best) == "number" and best > 0 then
			timer:SetProgress(elapsed / best)
		else
			timer:SetProgress(0)
		end
	end)
end

--[=[
	IS THIS RUN COMPARABLE TO A CLEAN ONE?

	Kept as a function rather than an inline conditional because the Luau
	parser does not accept a multi-line `if ... then ... else ... end`
	EXPRESSION in an assignment -- it reads the closing `end` as the end of
	the enclosing block and then wants a `)`. The compile step caught it;
	the offline suite never would have, because it never loads this file.

	True means "no checkpoint was used, the time is a record". A missing
	speed service counts as clean: the finish must still be reported, and
	an unranked run that is never sent is a lost time, which is worse than
	a time that should have been unranked.
]=]
function Run.isRanked(): boolean
	if not (speed and speed.runState) then
		return true
	end
	return Checkpoints.ranked(speed.runState())
end

--- A deploy was confirmed by the server: the body is in `id`, start the clock.
---@param id string
function Run.enterMap(id: string)
	beginRun(id)
end

--[=[
	LEFT THE MAP -- stop the clock and forget the run.

	This is what "leave to menu" is for the run: without it the mode says Menu
	and the stopwatch keeps counting behind the menu, so the next map opens with
	a total inherited from a run nobody finished. `beginRun` would fix the clock
	on the next deploy, but the stale total is on screen until then.
]=]
function Run.leave()
	mapId = ""
	state = RunCore.forMap("")
	accumulator = 0
	leftPlate = true
	if timer then
		timer:SetVisible(false)
		timer:SetTotal(RunCore.format(0))
		timer:SetSplits({})
	end
end

--- Press R. The body is moved by the server, so the clock waits for the answer.
function Run.restart()
	local remote = ReplicatedStorage:FindFirstChild("GodlikeRemotes")
		and ReplicatedStorage.GodlikeRemotes:FindFirstChild("GodlikeRestartMap")
	if not (remote and remote:IsA("RemoteFunction")) then
		return
	end
	local callOk, serverOk, result, spawn = pcall(function()
		return remote:InvokeServer()
	end)
	if not callOk or serverOk ~= true then
		warn(string.format("[godlike run] restart refused: %s", tostring(if callOk then result else serverOk)))
		return
	end
	--[=[
		result is the map id, spawn is the CFrame the server put the body at.
		The controller integrates its own position, so it has to be told the
		same destination or it writes the old one back on the next step.
	]=]
	if spawn then
		movement.teleportTo(spawn.Position)
	end
	beginRun(tostring(result))
end

function Run.Stop(_self: any, _manager: any)
	if connection then
		connection:Disconnect()
		connection = nil
	end
	if restartConnection then
		restartConnection:Disconnect()
		restartConnection = nil
	end
	if timer then
		timer:Destroy()
		timer = nil
	end
end

function Run.Debug(_self: any, _manager: any): { [string]: any }
	return {
		map = if mapId ~= "" then mapId else "(none)",
		phase = state.Phase,
		zone = if state.Zone ~= "" then state.Zone else "(none)",
		splits = #state.Splits,
	}
end

--- The live run, for the dump.
--- The map this client is running, or "" before a deploy. The game menu's map
--- tab reads it -- the client already knows, because the menu asked for it.
function Run.mapId(): string
	return mapId
end

function Run.runState(): any
	return state
end

return Run
