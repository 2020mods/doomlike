--!strict

--[=[
	A RUN, AS A STATE MACHINE.

	One player, one map, one clock. This file knows nothing about Roblox: no
	players, no parts, no remotes. It is handed a zone id and a timestamp, and
	it says what the run looks like afterwards. That is what makes it testable
	offline, and what keeps the timer honest -- there is exactly one place
	where a split is recorded, and it is this one.

	THE SHAPE OF A RUN

	    idle ──(enter ZoneNN)──> running ──(touch Endpoint)──> finished
	                               │  ▲
	                     (next zone)│  │(back to a previous zone)
	                               ▼  │
	                            still running, split recorded

	SPLITS ARE PER ZONE, TIME IS NOT.

	Entering Zone01 starts the clock. Entering Zone02 records the time spent in
	Zone01 and starts Zone02's. The run's total is the sum of every split taken
	so far plus the live one -- so the total shown while running is real, not
	an estimate, and finishing does not have to re-add anything.

	WHY THE LIVE SPLIT IS COMPUTED AND NOT STORED

	A split in progress changes every frame. Storing `now - startedAt` in the
	state would mean the state object is never reusable between two calls and
	every reader has to know when it was last written. `totalSeconds(state,
	now)` is a question, not a field.

	RE-ENTERING A ZONE IS NOT A NEW SPLIT.

	Touched fires on both edges, players bounce on the edge of a volume, and a
	zone that overlaps another one fires twice in one frame. If every entry
	closed a split, the totals would grow every time someone stood still on a
	boundary. The rule: entering the zone you are already in does nothing;
	entering a different zone closes the current split exactly once.
]=]

local RunCore = {}

export type Split = {
	Zone: string,
	Seconds: number,
}

export type State = {
	-- "idle" | "running" | "finished"
	Phase: string,
	MapId: string,
	-- The zone the player is standing in, or "" before the first one.
	Zone: string,
	-- When this zone was entered; nil when not running.
	ZoneStartedAt: number?,
	-- Every closed split, in the order they closed.
	Splits: { Split },
	-- Clock time at the finish.
	FinishedAt: number?,
}

--- A run that has not started.
---@return State
function RunCore.new(): State
	return {
		Phase = "idle",
		MapId = "",
		Zone = "",
		ZoneStartedAt = nil,
		Splits = {},
		FinishedAt = nil,
	}
end

--- The run for a map, starting now. Called when the player arrives.
---@param mapId string
---@return State
function RunCore.forMap(mapId: string): State
	local state = RunCore.new()
	state.MapId = mapId
	return state
end

--- Total seconds on the clock at `now`, including the live split.
---@param state State
---@param now number
---@return number
function RunCore.totalSeconds(state: State, now: number): number
	local total = 0
	for _, split in state.Splits do
		total += split.Seconds
	end
	if state.Phase == "running" and state.ZoneStartedAt then
		total += math.max(0, now - (state.ZoneStartedAt :: number))
	end
	return total
end

--- Seconds recorded for one zone, or nil when that zone has no split yet.
---@param state State
---@param zone string
---@return number?
function RunCore.splitOf(state: State, zone: string): number?
	for _, split in state.Splits do
		if split.Zone == zone then
			return split.Seconds
		end
	end
	return nil
end

--- Close the open split, if there is one, and clear the open zone.
---@param state State
---@param now number
local function closeSplit(state: State, now: number)
	if state.Phase ~= "running" or not state.ZoneStartedAt then
		return
	end
	if state.Zone == "" then
		return
	end
	local seconds = math.max(0, now - (state.ZoneStartedAt :: number))
	table.insert(state.Splits, { Zone = state.Zone, Seconds = seconds })
	state.ZoneStartedAt = nil
	state.Zone = ""
end

--[=[
	ENTER A ZONE.

	Returns the state and whether this was a real transition. The boolean
	matters to the caller: it decides whether to send an update to the server
	and redraw the timer, and a player standing on a boundary must not cause
	either.
]=]
---@param state State
---@param zone string
---@param now number
---@return State, boolean
function RunCore.enterZone(state: State, zone: string, now: number): (State, boolean)
	if state.Phase == "finished" then
		return state, false
	end
	if zone == "" or zone == state.Zone then
		return state, false
	end

	if state.Phase == "idle" then
		-- The first zone starts the clock. No split to close: there was no
		-- time before this point that belongs to the map.
		state.Phase = "running"
	else
		closeSplit(state, now)
	end

	state.Zone = zone
	state.ZoneStartedAt = now
	return state, true
end

--- Touch the Endpoint. Closes the last split and stops the clock.
---@param state State
---@param now number
---@return State, boolean
function RunCore.finish(state: State, now: number): (State, boolean)
	if state.Phase ~= "running" then
		return state, false
	end
	closeSplit(state, now)
	state.Phase = "finished"
	state.FinishedAt = now
	return state, true
end

--- Leave the map. Nothing is recorded: an abandoned run is not a time.
---@param state State
---@return State
function RunCore.abandon(state: State): State
	state.Phase = "idle"
	state.Zone = ""
	state.ZoneStartedAt = nil
	state.FinishedAt = nil
	table.clear(state.Splits)
	return state
end

--- "01:23.45" -- minutes, seconds, hundredths.
---@param seconds number
---@return string
function RunCore.format(seconds: number): string
	local clamped = math.max(0, seconds)
	local minutes = math.floor(clamped / 60)
	local rest = clamped - minutes * 60
	return string.format("%02d:%05.2f", minutes, rest)
end

--- The splits as text, one per line, for the HUD.
---@param state State
---@param now number
---@return { string }
function RunCore.lines(state: State, now: number): { string }
	local out: { string } = {}
	for index, split in state.Splits do
		table.insert(out, string.format("%d. %-6s  %s", index, split.Zone, RunCore.format(split.Seconds)))
	end
	if state.Phase == "running" and state.Zone ~= "" and state.ZoneStartedAt then
		table.insert(
			out,
			string.format("%d. %-6s  %s", #state.Splits + 1, state.Zone, RunCore.format(now - state.ZoneStartedAt))
		)
	end
	return out
end

return RunCore
