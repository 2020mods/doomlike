--!strict

--[=[
	THE RECORD OF WHO FINISHED WHAT, IN HOW LONG.

	The client times its own run and reports it when the Endpoint is touched.
	That report is a claim, not a fact -- so the server checks the parts of it
	it can check and stores the rest.

	WHAT IS CHECKED

	  * the map id exists (a claim about MAP77 in a place with no MAP77 is a
	    bug or a cheat, and either way it is not a record);
	  * the time is a positive finite number of seconds;
	  * the player is actually in that map.

	WHAT IS NOT CHECKED, AND WHY

	Whether the player really ran it. The zones are client-side, the clock is
	client-side, and a server that re-simulated every run would be a second
	movement implementation. The honest position is: this is a scoreboard for
	friends, not an anticheat, and it says so.

	THE STORE IS AN ATTRIBUTE, NOT A DATASTORE.

	DataStore needs an API call budget, a retry policy, and a Studio setting
	nobody has turned on; none of that is worth adding before there is a map to
	finish. What there IS: a per-player table of best times, kept on the player
	so the leaderboard can read it without a remote, and printed at the finish
	so a test run is visible in Output.

	When persistence is wanted, this module is the one place to add it.
]=]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local RunRecord = {
	Name = "RunRecord",
	Dependencies = { "MapService", "Remotes" },
}

local mapService: any = nil
local remotes: any = nil
local remote: RemoteEvent? = nil
local connection: RBXScriptConnection? = nil

--- Best seconds per map, per player. Lives as long as the session does.
local best: { [Player]: { [string]: number } } = {}

--- Every finish, newest last. Bounded so a long session cannot grow it.
local history: { { Player: string, MapId: string, Seconds: number } } = {}
local HISTORY_LIMIT = 50

--- A plausible time: positive, finite, and not longer than a day.
---@param seconds any
---@return boolean
local function plausible(seconds: any): boolean
	if type(seconds) ~= "number" then
		return false
	end
	local value = seconds :: number
	return value == value and value > 0 and value < 86400
end

---@param player Player
---@param mapId any
---@param seconds any
---@return
---@param player Player
---@param mapId any
---@param seconds any
---@param _splits any the per-zone splits, not used by the record itself
---@param ranked any false when the run used a checkpoint
local function record(player: Player, mapId: any, seconds: any, _splits: any, ranked: any)
	if type(mapId) ~= "string" then
		warn(string.format("[godlike run] %s reported a finish with a non-string map", player.Name))
		return
	end
	if not plausible(seconds) then
		warn(string.format(
			"[godlike run] %s reported %s for %s; refusing a time that is not a positive number of seconds",
			player.Name,
			tostring(seconds),
			mapId
		))
		return
	end
	if mapService.mapOf(player) ~= mapId then
		warn(string.format(
			"[godlike run] %s finished %s but is registered in %s; ignoring",
			player.Name,
			mapId,
			tostring(mapService.mapOf(player))
		))
		return
	end

	--[=[
		A RUN WITH A CHECKPOINT RESP AWN IS NOT A RECORD.

		The rank is the whole point of having checkpoints in a scored mode: the
		player who fell and came back to their stage has still done the map,
		and telling them they are slower than everyone who did not fall is
		one thing -- but writing a number that was earned with a respawn into
		the SAME table as the no-respawn times makes the table meaningless.

		So a respawned run is REPORTED and not STORED, and the player is told
		which of the two happened. The flag comes from the client because the
		client is where the run lives; a client that lies about it is lying
		about its place on a scoreboard for friends, which is the same trust
		boundary RunRecord already runs on. `ranked ~= false` rather than
		`ranked == true` keeps an older client (`nil`) writing records, so the
		two versions of the client do not have to ship together.
	]=]
	if ranked == false then
		print(string.format(
			"[godlike run] %s finished %s in %.2fs with a respawn -- not recorded",
			player.Name,
			mapId,
			seconds :: number
		))
		return
	end

	local theirBest = best[player]
	if not theirBest then
		theirBest = {}
		best[player] = theirBest
	end

	local previous = theirBest[mapId]
	local improvement = previous == nil or (seconds :: number) < previous
	if improvement then
		theirBest[mapId] = seconds :: number
		player:SetAttribute("GodlikeBest_" .. mapId, seconds :: number)
	end

	table.insert(history, { Player = player.Name, MapId = mapId, Seconds = seconds :: number })
	while #history > HISTORY_LIMIT do
		table.remove(history, 1)
	end

	print(string.format(
		"[godlike run] %s finished %s in %.2fs%s",
		player.Name,
		mapId,
		seconds :: number,
		if improvement then " -- personal best" else ""
	))
end

function RunRecord.Init(_self: any, manager: any)
	mapService = manager:get("MapService")
	remotes = manager:get("Remotes")
end

function RunRecord.Start(_self: any, _manager: any)
	--[=[
		A MISSED EVENT IS THE WORST KIND OF FAILURE.

		This used to create the `RemoteEvent` and connect the listener on the
		next line. Between those two lines the event exists and has nobody
		listening, and a client that fires in that window has its finish
		DROPPED -- `FireServer` on an event with no listener returns normally.
		The finish is lost with no error on either side.

		The instance is the project's now, so it is listening from the first
		frame of the server. Only the handler is attached here.
	]=]
	local event = remotes.event("GodlikeFinishRun")
	if not event then
		warn("[godlike run] no GodlikeFinishRun remote; finishes will not be recorded. Sync the project.")
		return
	end
	remote = event
	connection = event.OnServerEvent:Connect(record)

	Players.PlayerRemoving:Connect(function(player)
		best[player] = nil
	end)
end

function RunRecord.Stop(_self: any, _manager: any)
	if connection then
		connection:Disconnect()
		connection = nil
	end
	if remote then
		-- The instance belongs to the project; the connection above is ours.
		remote = nil
	end
	table.clear(best)
	table.clear(history)
end

--[=[
	THE TWO ANSWERS A ROSTER ASKS FOR, AND WHY THEY ARE NOT ONE TABLE.

	`best` is per map -- a player is not "fast", they are fast on MAP01 -- so
	the roster needs the player's best across all maps AND the map it was set
	on, which are two numbers and one name. `history` is a list of every
	finish in the session, so the count is a scan; the session is small and the
	scan happens when somebody opens a screen, not per frame.
]=]

--- The player's best time across every map, and the map it was set on.
---@param player Player
---@return string?, number?
function RunRecord.bestOfAll(player: Player): (string?, number?)
	local theirBest = best[player]
	if not theirBest then
		return nil, nil
	end
	local bestMap, bestSeconds = nil, nil
	for mapId, seconds in theirBest do
		if bestSeconds == nil or seconds < bestSeconds then
			bestMap, bestSeconds = mapId, seconds
		end
	end
	return bestMap, bestSeconds
end

--- How many runs this player has finished in this session.
---@param player Player
---@return number
function RunRecord.finishesOf(player: Player): number
	local count = 0
	for _, row in history do
		if row.Player == player.Name then
			count += 1
		end
	end
	return count
end

--- The best time this player has for this map, or nil.
---@param player Player
---@param mapId string
---@return number?
function RunRecord.bestOf(player: Player, mapId: string): number?
	local theirBest = best[player]
	return if theirBest then theirBest[mapId] else nil
end

function RunRecord.Debug(_self: any, _manager: any): { [string]: any }
	local entries: { string } = {}
	for _, row in history do
		table.insert(entries, string.format("%s %s %.2f", row.Player, row.MapId, row.Seconds))
	end
	return {
		remote = if remote then "ready" else "missing",
		finishes = #history,
		recent = table.concat(entries, " | "),
	}
end

return RunRecord
