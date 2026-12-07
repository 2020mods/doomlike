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

local Shared = ReplicatedStorage:WaitForChild("Shared")
local RunCore = require(Shared:WaitForChild("maps"):WaitForChild("RunCore"))
local MapDefs = require(Shared:WaitForChild("maps"):WaitForChild("MapDefs"))

local Run = {
	Name = "Run",
	Dependencies = { "GameMode", "Movement", "TimerPanel" },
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
local gameMode: any = nil
local accumulator = 0
local connection: RBXScriptConnection? = nil
local restartConnection: RBXScriptConnection? = nil

--- The zone the point is inside, or "".
---@param map any
---@param position Vector3
---@return string
local function zoneAt(map: any, position: Vector3): string
	for _, zone in map.Zones do
		local half = zone.Size * 0.5
		local dx, dy, dz = position.X - zone.Position.X, position.Y - zone.Position.Y, position.Z - zone.Position.Z
		if math.abs(dx) <= half.X and math.abs(dy) <= half.Y and math.abs(dz) <= half.Z then
			return zone.Id
		end
	end
	return ""
end

--- Is the point inside the Endpoint's box?
---@param map any
---@param position Vector3
---@return boolean
local function atEnd(map: any, position: Vector3): boolean
	if not map.End then
		return false
	end
	local size = map.EndSize or Vector3.new(0, 0, 0)
	local half = size * 0.5
	local dx, dy, dz = position.X - map.End.X, position.Y - map.End.Y, position.Z - map.End.Z
	return math.abs(dx) <= half.X and math.abs(dy) <= half.Y and math.abs(dz) <= half.Z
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
	timer = manager:get("TimerPanel").new()
end

function Run.Start(_self: any, _manager: any)
	restartConnection = game:GetService("UserInputService").InputBegan:Connect(function(input: InputObject, processed: boolean)
		if processed then
			return
		end
		if input.KeyCode == Enum.KeyCode.R and state.Phase ~= "idle" then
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
		if accumulator >= DETECT_PERIOD and state.Phase ~= "finished" then
			accumulator = 0

			local zone = zoneAt(map, root.Position)
			if zone ~= "" then
				local changed
				state, changed = RunCore.enterZone(state, zone, now)
				if changed then
					print(string.format("[godlike run] %s -> %s at %s", mapId, zone, RunCore.format(RunCore.totalSeconds(state, now))))
				end
			end

			if atEnd(map, root.Position) then
				local finished
				state, finished = RunCore.finish(state, now)
				if finished then
					local seconds = RunCore.totalSeconds(state, now)
					timer:Flash()
					print(string.format("[godlike run] %s finished in %s", mapId, RunCore.format(seconds)))
					local remote = ReplicatedStorage:FindFirstChild("GodlikeFinishRun")
					if remote and remote:IsA("RemoteEvent") then
						remote:FireServer(mapId, seconds, state.Splits)
					end
				end
			end
		end

		timer:SetTotal(if state.Phase == "finished" then "FINISHED" else RunCore.format(RunCore.totalSeconds(state, now)))
		timer:SetSplits(RunCore.lines(state, now))
	end)
end

--- A deploy was confirmed by the server: the body is in `id`, start the clock.
---@param id string
function Run.enterMap(id: string)
	beginRun(id)
end

--- Press R. The body is moved by the server, so the clock waits for the answer.
function Run.restart()
	local remote = ReplicatedStorage:FindFirstChild("GodlikeRestartMap")
	if not (remote and remote:IsA("RemoteFunction")) then
		return
	end
	local callOk, serverOk, result = pcall(function()
		return remote:InvokeServer()
	end)
	if not callOk or serverOk ~= true then
		warn(string.format("[godlike run] restart refused: %s", tostring(if callOk then result else serverOk)))
		return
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
function Run.runState(): any
	return state
end

return Run
