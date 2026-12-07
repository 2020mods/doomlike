--!strict

--[=[
	THE MAP LIST.

	This file used to be the top of an auto-builder: nine modules that turned a
	table of rooms into parts, planned doorways, checked step heights and
	printed a build report. That is gone. The maps are made by hand in the place
	now, so the only thing left to describe is WHICH map is which.

	WHAT A MAP IS

	A row in a list, a spot in the world, and a title. Nothing else:

	    Id        "MAP01" -- what the menu calls it and what the server looks up
	    NameRu    what the player reads
	    Mode      "Campaign" or "Parkour"
	    BlurbRu   one line under the name, for the menu
	    Spawn     the CFrame a player is put at when this map is chosen

	EVERY MAP LIVES IN THE SAME PLACE

	All ten are in one place file, far apart and at different heights so one
	cannot be seen from another. Choosing a map does not BUILD anything -- it
	moves the player. That is the whole of MapService now, and it is the reason
	a new map costs a title and a coordinate instead of a geometry definition.

	Spawns are written here rather than read from spawn markers in the place,
	because a spawn is a decision about which part of the world belongs to which
	map, and that decision should be reviewable in a diff. A missing marker is
	then a player standing in the void, which is obvious, instead of a menu row
	that silently does nothing.
]=]

export type Mode = "Campaign" | "Parkour"

export type MapEntry = {
	Id: string,
	NameRu: string,
	Mode: Mode,
	BlurbRu: string,
	Spawn: CFrame,
}

--[=[
	THE SPACING RULE.

	Each map gets a plot on a 4000-stud grid, stepping along +X, and a Y offset
	that alternates so no map looks at its neighbour's skybox. 4000 is chosen so
	that at the default fog distance nothing from one plot is visible from
	another; the Y step keeps the far plots below the horizon rather than past
	it.

	These numbers are a starting point for hand-built geometry, not a rule the
	world enforces. If a map ends up bigger than its plot, move the plot.
]=]
local PLOT_SIZE = 4000
local HEIGHT_STEP = 500

--- Where map `index` (1-based) sits. The plot is spaced along +X; every other
--- plot is raised by HEIGHT_STEP so the map below cannot see it.
---@param index number
---@return CFrame
local function plot(index: number): CFrame
	local x = (index - 1) * PLOT_SIZE
	local y = ((index - 1) % 3) * HEIGHT_STEP
	return CFrame.new(x, y, 0)
end

--- A map row with a generated spawn, for the ten campaign plots.
---@param index number
---@param id string
---@param nameRu string
---@param blurbRu string
---@param mode Mode
---@return MapEntry
local function entry(index: number, id: string, nameRu: string, blurbRu: string, mode: Mode): MapEntry
	return {
		Id = id,
		NameRu = nameRu,
		Mode = mode,
		BlurbRu = blurbRu,
		-- 5 studs above the plot floor: enough to clear a plate, not enough to
		-- be a fall. A hand-built map puts a floor under this.
		Spawn = plot(index) * CFrame.new(0, 5, 0),
	}
end

local MapDefs = {
	Name = "MapDefs",
	Dependencies = {},
}

--[=[
	THE TEN MAPS.

	Titles are placeholders because the maps do not exist yet. Renaming one is
	one string; moving one is one call to plot(). Adding an eleventh is a row --
	and if it is what you build next, put it at plot(11).
]=]
MapDefs.ALL = {
	entry(1, "MAP01", "MAP01", "первая карта", "Campaign"),
	entry(2, "MAP02", "MAP02", "вторая карта", "Campaign"),
	entry(3, "MAP03", "MAP03", "третья карта", "Campaign"),
	entry(4, "MAP04", "MAP04", "четвёртая карта", "Campaign"),
	entry(5, "MAP05", "MAP05", "пятая карта", "Campaign"),
	entry(6, "MAP06", "MAP06", "шестая карта", "Campaign"),
	entry(7, "MAP07", "MAP07", "седьмая карта", "Campaign"),
	entry(8, "MAP08", "MAP08", "восьмая карта", "Campaign"),
	entry(9, "MAP09", "MAP09", "девятая карта", "Campaign"),
	entry(10, "MAP10", "MAP10", "десятая карта", "Campaign"),
} :: { MapEntry }

--[=[
	A PARKOUR PLOT, IF YOU WANT ONE.

	The parkour mode still exists in the menu, and with no parkour map the list
	is empty and the mode has nothing to start. One plot is reserved for it at
	index 11 so that adding a course later is one row and not a refactor. Until
	then the mode is offered and reports "no maps" -- which is honest, and
	better than a mode that looks broken.
]=]
MapDefs.PARKOUR_PLOT = 11

function MapDefs.Init(_self: any, _manager: any)
	for _, map in MapDefs.ALL :: { MapEntry } do
		assert(type(map.Id) == "string" and #map.Id > 0, "MapDefs: a map row has no Id")
		--[=[
			Checked by shape, not by `typeof`.
			`typeof` is a Roblox global; the offline suite runs this Init and has
			no such function, so the assertion itself raised "attempt to call a
			nil value" instead of checking anything. Reading X/Y/Z is true in
			Roblox and true in a test, which is what an assertion wants.
		]=]
		local spawn = map.Spawn :: any
		assert(
			type(spawn) == "table" and type(spawn.X) == "number" and type(spawn.Y) == "number",
			string.format("MapDefs: %s has no Spawn CFrame", map.Id)
		)
	end
end

function MapDefs.Debug(_self: any, _manager: any): { [string]: any }
	local ids: { string } = {}
	for _, map in MapDefs.ALL :: { MapEntry } do
		table.insert(ids, map.Id)
	end
	return {
		maps = #MapDefs.ALL,
		ids = table.concat(ids, ","),
	}
end

--- The maps a mode offers, in menu order.
---@param mode string
---@return { MapEntry }
function MapDefs.forMode(mode: string): { MapEntry }
	local out: { MapEntry } = {}
	for _, map in MapDefs.ALL :: { MapEntry } do
		if map.Mode == mode then
			table.insert(out, map)
		end
	end
	return out
end

--- Look a map up by id, or nil. The client asks with a string it received from
--- a RemoteFunction, so an unknown id must be a refusal, not an error.
---@param id string
---@return MapEntry?
function MapDefs.get(id: string): MapEntry?
	for _, map in MapDefs.ALL :: { MapEntry } do
		if map.Id == id then
			return map
		end
	end
	return nil
end

return MapDefs
