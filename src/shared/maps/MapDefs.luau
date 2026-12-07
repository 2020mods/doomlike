--!strict

--[=[
	THE MAP REGISTRY.

	Deliberately thin. The types, the palette and the physical constants live in
	`MapKit`; the maps live in `Map01`, `Map02`, `Parkour01`; the builder lives in
	`MapBuilder`. This file only knows the LIST.

	That split is not tidiness, it is what makes the dependency graph acyclic.
	The first version had the type module require the maps so it could expose
	`MapDefs.ALL` -- and every map required the type module for its types and
	its palette. Luau resolves `require` at load time, so that is a cycle: the
	second module to load gets a half-initialised table, or the VM refuses and
	the whole maps folder silently fails to exist.

	The cycle was invisible until the maps were actually loaded offline. Lesson
	worth keeping: a require cycle in Roblox is not a warning, it is a missing
	folder in the Explorer and a "module is not a valid member" somewhere else
	entirely.
]=]

local MapKit = require(script.Parent.MapKit)

local MapDefs = {}

MapDefs.MAP01 = require(script.Parent.Map01)
MapDefs.MAP02 = require(script.Parent.Map02)
MapDefs.PARKOUR01 = require(script.Parent.Parkour01)

--- Every map, in the order the main menu shows them.
MapDefs.ALL = { MapDefs.MAP01, MapDefs.MAP02, MapDefs.PARKOUR01 }

--- The maps a mode offers, in menu order.
---@param mode string
---@return { MapKit.MapDef }
function MapDefs.forMode(mode: string): { MapKit.MapDef }
	local out: { MapKit.MapDef } = {}
	for _, map in MapDefs.ALL do
		if map.Mode == mode then
			table.insert(out, map)
		end
	end
	return out
end

--- Look a map up by id, or nil. Used by the builder for opening targets, so it
--- must not assume the id is valid.
---@param id string
---@return MapKit.MapDef?
function MapDefs.get(id: string): MapKit.MapDef?
	for _, map in MapDefs.ALL do
		if map.Id == id then
			return map
		end
	end
	return nil
end

--- Look a room up inside a map.
---@param mapDef MapKit.MapDef
---@param id string
---@return MapKit.Room?
function MapDefs.getRoom(mapDef: MapKit.MapDef, id: string): MapKit.Room?
	for _, room in mapDef.Rooms do
		if room.Id == id then
			return room
		end
	end
	return nil
end

return MapDefs
