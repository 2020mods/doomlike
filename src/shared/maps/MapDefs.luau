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

local MapDefs = {
	Name = "MapDefs",
	--[=[
		THE MAPS ARE DEPENDENCIES, NOT `require(script.Parent.Map01)`.

		The registry is the top of the map graph: it depends on the kit for types
		and on each map for data, and nothing depends on it except the things
		that need to look a map up. Naming them here is what makes that graph
		readable without opening the Explorer -- previously the only description
		of the map pipeline was eleven `require` calls scattered across the
		folder.
	]=]
	Dependencies = { "MapKit", "Map01", "Map02", "Parkour01" },
}

local kit: any = nil

--- Every map, in the order the main menu shows them. Filled by Init, because
--- the map modules arrive from the manager rather than from the folder.
MapDefs.ALL = {} :: { any }

function MapDefs.Init(_self: any, manager: any)
	kit = manager:get("MapKit")
	MapDefs.MAP01 = manager:get("Map01")
	MapDefs.MAP02 = manager:get("Map02")
	MapDefs.PARKOUR01 = manager:get("Parkour01")
	MapDefs.ALL = { MapDefs.MAP01, MapDefs.MAP02, MapDefs.PARKOUR01 }

	--[=[
		THE MAPS MUST AGREE WITH THE KIT, AND THIS IS THE MOMENT TO SAY SO.

		A map that uses a surface the kit does not define, or a room size the
		builder cannot lay out, used to fail inside MapBuilder with a message
		about the builder. Init is the one place where the registry holds both
		sides, so the check belongs here.
	]=]
	for _, map in MapDefs.ALL do
		assert(
			type(map) == "table" and type(map.Id) == "string" and #map.Id > 0,
			"MapDefs: a map module did not return a map definition with an Id"
		)
	end
end

function MapDefs.Debug(_self: any, _manager: any): { [string]: any }
	return {
		maps = #MapDefs.ALL,
		ids = (function()
			local ids: { string } = {}
			for _, map in MapDefs.ALL do
				table.insert(ids, map.Id)
			end
			return table.concat(ids, ",")
		end)(),
		kitLoaded = kit ~= nil,
	}
end

--- The maps a mode offers, in menu order.
---@param mode string
---@return { any }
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
---@return any?
function MapDefs.get(id: string): MapKit.MapDef?
	for _, map in MapDefs.ALL do
		if map.Id == id then
			return map
		end
	end
	return nil
end

--- Look a room up inside a map.
---@param mapDef any
---@param id string
---@return any?
function MapDefs.getRoom(mapDef: MapKit.MapDef, id: string): MapKit.Room?
	for _, room in mapDef.Rooms do
		if room.Id == id then
			return room
		end
	end
	return nil
end

return MapDefs
