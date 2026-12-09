--!strict

--[=[

	WHO IS HERE, AND WHAT THEY HAVE DONE.

	The Tab screen is a full-page list of the players in the place with the
	facts a server browser would show: their name, how long they have been
	here, which map they are in, and their best time. "Who finished what" is the
	one question a scoreboard exists to answer, and until now the answer lived
	in three modules that did not know about each other.

	WHY THE FACTS COME FROM HERE AND NOT FROM THE CLIENT.

	Three of the four are already server facts: `PlaytimeSeconds` (an attribute
	PlaytimeService writes), `MapService.mapOf` (an authoritative table), and
	`RunRecord` (which accepted the finish and checked it). A client that
	computed them from things it could see would show a different screen to
	each player, and the screen would be a guess.

	THE CLIENT'S OWN RUN IS THE FOURTH FACT, AND IT STAYS ON THE CLIENT.

	The stage, the respawn count and the rank belong to the run in progress,
	which lives on the player's own machine because the clock and the fall test
	do. The roster merges them into the local row: the client sends its own
	summary when it asks, and the server puts it in the row for that player.
	That number is a claim, exactly like the finish time is a claim -- the
	module says so in the same words RunRecord does.

	WHY A REMOTE FUNCTION.

	Tab is pressed, nothing is on a timer, and the answer is wanted once. An
	event would need the client to say which request an answer belonged to, and
	the roster has no other events. One call, one table back.

]=]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Roster = {
	Name = "Roster",
	Dependencies = { "MapService", "RunRecord", "Remotes" },
}

local mapService: any = nil
local runRecord: any = nil
local remotes: any = nil
local remote: RemoteFunction? = nil

--- What one row holds. Numbers are nil when they do not exist yet, which the
--- widget draws as a dash -- not as zero, which would claim a time of 0.00.
export type Row = {
	Name: string,
	UserId: number,
	IsMe: boolean,
	PlaytimeSeconds: number,
	Map: string?,
	BestMap: string?,
	BestSeconds: number?,
	Finishes: number,
	-- From the asking client's own run, for its own row only.
	Stage: string?,
	Respawns: number?,
	Ranked: boolean?,
}

---@param asker Player
---@param own any the asking client's summary, or nil
---@return { Row }
local function snapshot(asker: Player, own: any): { Row }
	local rows: { Row } = {}
	for _, player in Players:GetPlayers() do
		local bestMap, bestSeconds = runRecord.bestOfAll(player)
		local row: Row = {
			Name = player.Name,
			UserId = player.UserId,
			IsMe = player == asker,
			PlaytimeSeconds = player:GetAttribute("PlaytimeSeconds") or 0,
			Map = mapService.mapOf(player),
			BestMap = bestMap,
			BestSeconds = bestSeconds,
			Finishes = runRecord.finishesOf(player),
		}
		if row.IsMe and type(own) == "table" then
			row.Stage = if type(own.Stage) == "string" then own.Stage else nil
			row.Respawns = if type(own.Respawns) == "number" then own.Respawns else nil
			row.Ranked = if type(own.Ranked) == "boolean" then own.Ranked else nil
		end
		table.insert(rows, row)
	end
	-- A player with a best time sorts above one without; then the longest
	-- session. The order is the screen's meaning, so it is decided once here
	-- rather than by each client's sort.
	table.sort(rows, function(a: Row, b: Row): boolean
		local aBest = a.BestSeconds or math.huge
		local bBest = b.BestSeconds or math.huge
		if aBest ~= bBest then
			return aBest < bBest
		end
		return a.PlaytimeSeconds > b.PlaytimeSeconds
	end)
	return rows
end

function Roster.Init(_self: any, manager: any)
	mapService = manager:get("MapService")
	runRecord = manager:get("RunRecord")
	remotes = manager:get("Remotes")
end

function Roster.Start(_self: any, _manager: any)
	-- The instance is the project's; only the handler is ours. Creating it here
	-- left a window between `.Parent` and `OnServerInvoke` in which a client
	-- opening Tab would call a function with no handler.
	local event = remotes.fn("GodlikeRoster")
	if not event then
		warn("[godlike roster] no GodlikeRoster remote; the Tab page will be empty. Sync the project.")
		return
	end
	remote = event

	event.OnServerInvoke = function(player: Player, own: any)
		return snapshot(player, own)
	end
end

function Roster.Stop(_self: any, _manager: any)
	if remote then
		-- Cleared, not destroyed: the instance is the project's.
		remote.OnServerInvoke = nil
		remote = nil
	end
end

function Roster.Debug(_self: any, _manager: any): { [string]: any }
	return {
		remote = if remote then "ready" else "missing",
		players = #Players:GetPlayers(),
	}
end

--- The rows, for a test or the command bar. Not used by the widget.
---@param asker Player
---@return { Row }
function Roster.rowsFor(asker: Player): { Row }
	return snapshot(asker, nil)
end

return Roster
