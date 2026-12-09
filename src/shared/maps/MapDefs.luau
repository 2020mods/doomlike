--!strict

--[=[
	THE MAP LIST, READ FROM THE PLACE.

	The maps live in Workspace as folders named MAP00, MAP01, MAP02, ... and
	this file LISTS them. It does not decide them. A folder that does not exist
	is not a map; a folder that does exist is, and the menu, the server and the
	teleport all read the same list.

	THE RANGE

	    MAP00        the lobby -- where players wait, and where a finished
	                 run goes back to
	    MAP01..MAP99 the maps

	The limit was two digits because the name IS the id: MAP100 would sort
	before MAP11, and a menu ordered by folder name is only correct while the
	names have one length.

	WHAT A MAP NEEDS, EXACTLY

	    MAP01              a Folder (or Model) in Workspace
	      Spawnpoint       a PART -- where the player arrives
	      Endpoint         a PART -- touching it finishes the map
	      Zone01, Zone02   PARTS -- invisible, non-colliding, one per section

	A map without a Spawnpoint is SKIPPED and says why. That is deliberate:
	the old code fell back to "top of the bounding box", which put players on
	whatever roof happened to be highest and read as a broken map. A folder
	that is not playable should not be offered.

	WHY PARTS AND NOT MODELS

	The per-map markers are addressed by exact name, and a Model called
	"Zone01" would be a second thing with the same name in the same folder --
	the detector would have to guess which one it got. Parts are also what
	`Touched` fires on, which is what the zone detector needs.

	WHY THE ZONES ARE NUMBERED

	Zone01, Zone02, ... Zone99 is the order the sections are run in, and the
	splits come out in that order. The numbering is the only thing that
	orders them: MAP01's geometry says nothing about which part is "second".

	WHY THE CLIENT CAN READ IT

	Workspace replicates: the folders are in the client's Workspace too, with
	their names and their parts. So the menu builds its list from the same
	place the server teleports to, and neither is a copy of the other.
]=]

export type Mode = "Campaign" | "Parkour"

export type Zone = {
	Id: string,
	Number: number,
	Position: Vector3,
	Size: Vector3,
}

--[=[
	A CHECKPOINT IS A PART THE MAP MAKES, NOT A NUMBER IN A TABLE.

	`CheckpointNN` is a Part, and the player is "in stage NN" while the hull
	overlaps it. `FloorY` is the stage's own idea of too low: the bottom of
	the checkpoint part minus a margin unless the part carries a `FloorY`
	attribute of its own, so a map can put a pit in one section and a basement
	in another without a world-wide kill plane.

	The stage exists as a part rather than as an id because that is the only
	way it survives being copied, moved and duplicated in Studio -- which is
	how maps are made here.
]=]
export type Checkpoint = {
	Id: string,
	Number: number,
	Position: Vector3,
	Size: Vector3,
	FloorY: number,
	-- The point a respawn puts the body AT, which is the marker itself raised
	-- by half a hull so the soles land on it rather than inside it.
	Respawn: Vector3,
}

export type MapEntry = {
	Id: string,
	Name: string,
	Mode: Mode,
	Blurb: string,
	Spawn: CFrame,
	-- Where touching finishes the map. nil for the lobby, which has no end.
	End: Vector3?,
	EndSize: Vector3?,
	-- Sorted by Number. Empty when the map has no zones, which is legal.
	Zones: { Zone },
	--[=[
		WHERE A FALL SENDS THE PLAYER BACK TO.

		Sorted by Number, like the zones. Empty means the map is a single
		stage and a fall sends the player to the Spawnpoint -- the honest
		behaviour for a map that was built without checkpoints, and the reason
		this is a list rather than an error.
	]=]
	Checkpoints: { Checkpoint },
	-- The Y below which a fall in this map counts as a fall. Derived from the
	-- map's own geometry: the lowest solid part in the folder, minus a body.
	-- A fixed number here would be wrong for every map built at a different
	-- height, and maps are built at different heights on purpose.
	FallY: number,
	IsLobby: boolean,
}

--[=[
	WHICH FOLDERS COUNT.

	MAP00..MAP99, exactly. A folder called "Map01", "MAP1" or "MAP01 copy" is
	not a map and must not appear in the menu -- and the reason to be strict is
	that a loose pattern would happily include the developer's scratch folder
	and teleport players into it.
]=]
local ID_PATTERN = "^MAP%d%d$"

local LOBBY_ID = "MAP00"

-- Zones, Spawnpoint and Endpoint are matched against these.
local ZONE_PATTERN = "^Zone(%d%d)$"
-- Checkpoint01 on the start plate, then one per stage boundary.
local CHECKPOINT_PATTERN = "^Checkpoint(%d%d)$"
local SPAWN_NAME = "Spawnpoint"

--[=[
	THE STANDING HULL, IN STUDS.

	72 map units at 13.2 units per stud -- the same body MovementConfig builds
	for the parkour profile, and the height every map's geometry is sized
	against. A spawn point is placed one of these above the plate so the
	soles land on it.
]=]
local SPAWN_HULL_HEIGHT = 72 / 13.2
local END_NAME = "Endpoint"

local MapDefs = {
	Name = "MapDefs",
	Dependencies = {},
}

--- Every map, sorted by id. Filled by Init from Workspace.
MapDefs.ALL = {} :: { MapEntry }

--- How many map folders were found but not listed, and why. Filled by Init.
MapDefs.SKIPPED = {} :: { { Name: string, Reason: string } }

--- Report a folder that looked like a map and could not be used.
---@param name string
---@param reason string
local function skip(name: string, reason: string)
	table.insert(MapDefs.SKIPPED, { Name = name, Reason = reason })
end

--- Read a StringValue child or a String attribute of `folder`.
---@param folder Instance
---@param name string
---@return string?
local function textOf(folder: Instance, name: string): string?
	local attribute = folder:GetAttribute(name)
	if type(attribute) == "string" and #attribute > 0 then
		return attribute :: string
	end
	local child = folder:FindFirstChild(name)
	if child and child:IsA("StringValue") then
		local value = (child :: any).Value
		if type(value) == "string" and #value > 0 then
			return value
		end
	end
	return nil
end

--- A BasePart child of the map folder with exactly this name, or nil.
---
--- Exact name, exact class. A Model here is a mistake the builder should hear
--- about rather than a thing to accept quietly, so a Model named "Spawnpoint"
--- produces a reason instead of a spawn.
---@param folder Instance
---@param name string
---@return BasePart?
local function partNamed(folder: Instance, name: string): BasePart?
	local child = folder:FindFirstChild(name)
	if child and child:IsA("BasePart") then
		return child :: BasePart
	end
	return nil
end

--- Where this map's Spawnpoint is, or nil and why not.
---@param folder Instance
---@return CFrame?, string?
local function spawnOf(folder: Instance): (CFrame?, string?)
	local marker = folder:FindFirstChild(SPAWN_NAME)
	if not marker then
		return nil, string.format(
			"no part called %s. Add a Part with that exact name where the player should arrive",
			SPAWN_NAME
		)
	end
	if not marker:IsA("BasePart") then
		return nil, string.format(
			"%s is a %s, not a Part. Rename it or make it a Part -- a Model here cannot be stood on",
			SPAWN_NAME,
			marker.ClassName
		)
	end
	--[=[
		ABOVE THE PLATE, BY THE HULL'S OWN HALF-HEIGHT, NOT BY "A FEW STUDS".

		The centre of the body is what gets placed, and the soles are half a
		hull below it -- 2.727 studs for the standing GoldSrc hull. A fixed
		+3 put the root at 4.9 over a plate whose top is 2.4, which leaves the
		soles at 2.17: INSIDE the plate by 0.227. That is the "I spawn next to
		the Spawnpoint, not on it" report -- the movement core then resolves
		the overlap by pushing the body out, sideways and up, on the first
		steps.

		So the offset is the plate's top plus HALF a hull: the CENTRE goes one
		half-height above the surface, which puts the soles exactly on it -- a
		standing body at rest, not a body being ejected, and not a body
		dropping.

		WHY NOT REUSE THE CURRENT PROFILE'S HULL: this module is shared and
		runs before any profile is chosen. The standing hull is the one every
		map is built against, and MovementConfig already owns the number.
	]=]
	local part = marker :: any
	local plate = part.Size :: Vector3
	local topY = part.Position.Y + plate.Y * 0.5
	return CFrame.new(part.Position.X, topY + SPAWN_HULL_HEIGHT * 0.5, part.Position.Z), nil
end

--- Every ZoneNN part in the folder, in numeric order.
---@param folder Instance
---@return { Zone }
local function zonesOf(folder: Instance): { Zone }
	local zones: { Zone } = {}
	for _, child in folder:GetChildren() do
		local number = string.match(child.Name, ZONE_PATTERN)
		if number and child:IsA("BasePart") then
			local part = child :: any
			table.insert(zones, {
				Id = child.Name,
				Number = tonumber(number) :: number,
				Position = part.Position,
				Size = part.Size,
			})
		end
	end
	-- Number, not Name: Zone01..Zone99 happen to sort the same way, but the
	-- zone number is what the split list is ordered by, so sort that.
	table.sort(zones, function(a, b)
		return a.Number < b.Number
	end)
	return zones
end

--- Every CheckpointNN part in the folder, in numeric order.
---
--- The respawn point is derived the same way the Spawnpoint is: the plate's
--- top plus half a standing hull, so the soles land on the marker. A marker
--- with no height would put the body's centre on it and half a body inside
--- the floor, which is the "spawn next to the checkpoint" report with a new
--- name.
---@param folder Instance
---@return { Checkpoint }
local function checkpointsOf(folder: Instance): { Checkpoint }
	local points: { Checkpoint } = {}
	for _, child in folder:GetChildren() do
		local number = string.match(child.Name, CHECKPOINT_PATTERN)
		if number and child:IsA("BasePart") then
			local part = child :: any
			local size = part.Size :: Vector3
			local position = part.Position :: Vector3
			-- A map may say where its own floor is; without it, the checkpoint
			-- part is the floor, because that is what the player stands on.
			local floorAttribute = part:GetAttribute("FloorY")
			local floorY = if type(floorAttribute) == "number"
				then floorAttribute :: number
				else position.Y + size.Y * 0.5
			table.insert(points, {
				Id = child.Name,
				Number = tonumber(number) :: number,
				Position = position,
				Size = size,
				FloorY = floorY,
				Respawn = Vector3.new(position.X, position.Y + size.Y * 0.5 + SPAWN_HULL_HEIGHT * 0.5, position.Z),
			})
		end
	end
	table.sort(points, function(a, b)
		return a.Number < b.Number
	end)
	return points
end

--- The Y below which this map considers the player fallen.
---
--- Derived from the parts the map actually has, not from a constant: maps are
--- built at different heights on purpose, and a world-wide kill plane would
--- be wrong for every one of them. A body and a half of margin below the
--- lowest solid surface means a player who is merely standing at the bottom
--- of a descending map is not "fallen", while one who missed a jump is.
---@param folder Instance
---@param spawnY number the Y the player arrives at
---@return number
local function fallYOf(folder: Instance, spawnY: number): number
	local lowest = spawnY
	for _, descendant in folder:GetDescendants() do
		if descendant:IsA("BasePart") then
			local part = descendant :: any
			-- Geometry only: a Folder, a Model or a StringValue has no Size,
			-- and a loop whose job is to report a number must not fall over on
			-- a node type it did not expect. This is also why the check is on
			-- the VALUES rather than on IsA: an unfinished part is still a
			-- part, and one bad node should not lose the whole map's floor.
			local position = part.Position
			local size = part.Size
			local collides = part.CanCollide
			if position and size and (collides == nil or collides == true) then
				local bottom = position.Y - size.Y * 0.5
				if bottom < lowest then
					lowest = bottom
				end
			end
		end
	end
	return lowest - SPAWN_HULL_HEIGHT
end

--- Build one row from one folder, or say why it cannot be a map.
---@param folder Instance
---@return MapEntry?, string?
local function readMap(folder: Instance): (MapEntry?, string?)
	local id = folder.Name
	if not string.match(id, ID_PATTERN) then
		return nil, "not a map id (expected MAP00..MAP99)"
	end

	local isLobby = id == LOBBY_ID

	local spawn, spawnProblem = spawnOf(folder)
	if not spawn then
		return nil, spawnProblem or "no spawn"
	end

	local mode = textOf(folder, "Mode")
	if mode ~= "Parkour" then
		-- Anything that is not an explicit parkour marker is campaign. A typo
		-- in the marker must not silently drop a map out of the campaign list.
		mode = "Campaign"
	end

	--[=[
		THE LOBBY HAS NO END, AND THAT IS NOT AN ERROR.

		Requiring an Endpoint on MAP00 would mean building a "finish" for a
		room whose whole job is to have nothing to finish. Every other map
		without one is a map that cannot be completed, so it is reported.
	]=]
	local endPoint: Vector3? = nil
	local endSize: Vector3? = nil
	if not isLobby then
		local finish = folder:FindFirstChild(END_NAME)
		if not finish then
			return nil, string.format(
				"no part called %s. Add a Part with that exact name where the map ends",
				END_NAME
			)
		end
		if not finish:IsA("BasePart") then
			return nil, string.format("%s is a %s, not a Part", END_NAME, finish.ClassName)
		end
		local finishPart = finish :: any
		endPoint = finishPart.Position
		endSize = finishPart.Size
	end

	return {
		Id = id,
		Name = textOf(folder, "Title") or (if isLobby then "Lobby" else id),
		Blurb = textOf(folder, "Blurb") or "",
		Mode = mode :: Mode,
		Spawn = spawn,
		End = endPoint,
		EndSize = endSize,
		Zones = if isLobby then {} else zonesOf(folder),
		Checkpoints = if isLobby then {} else checkpointsOf(folder),
		FallY = fallYOf(folder, spawn.Y),
		IsLobby = isLobby,
	}, nil
end

--- Scan Workspace for map folders, in id order.
---@param root Instance?
function MapDefs.refresh(root: Instance?)
	local container = root or workspace
	MapDefs.ALL = {}
	MapDefs.SKIPPED = {}

	local folders: { Instance } = {}
	for _, child in container:GetChildren() do
		if child:IsA("Folder") or child:IsA("Model") then
			--[=[
				MODELS COUNT AS WELL AS FOLDERS.

				A map is "a thing in Workspace called MAP01". Whether someone
				parented it as a Folder or as a Model is a detail of how they
				built it, and refusing one of the two would make the menu
				silently ignore half the maps in the place.
			]=]
			if string.match(child.Name, ID_PATTERN) then
				table.insert(folders, child)
			end
		end
	end

	-- MAP10 after MAP09, which a plain string sort does not give.
	table.sort(folders, function(a, b)
		return a.Name < b.Name
	end)

	for _, folder in folders do
		local entry, problem = readMap(folder)
		if entry then
			table.insert(MapDefs.ALL, entry)
		else
			--[=[
				A FOLDER THAT LOOKS LIKE A MAP BUT CANNOT BE ONE IS REPORTED.

				Dropping it silently is how "MAP04 does not appear in the menu"
				becomes an afternoon: the folder is right there in Workspace, so
				the list must be wrong. It is in SKIPPED, and Debug() prints it.
			]=]
			skip(folder.Name, problem or "unknown")
		end
	end
end

function MapDefs.Init(_self: any, _manager: any)
	MapDefs.refresh()
end

function MapDefs.Debug(_self: any, _manager: any): { [string]: any }
	local ids: { string } = {}
	for _, map in MapDefs.ALL :: { MapEntry } do
		table.insert(ids, map.Id)
	end
	local skipped: { string } = {}
	for _, entry in MapDefs.SKIPPED :: { any } do
		table.insert(skipped, string.format("%s (%s)", entry.Name, entry.Reason))
	end
	local zoneCount = 0
	for _, map in MapDefs.ALL :: { MapEntry } do
		zoneCount += #map.Zones
	end
	return {
		maps = #MapDefs.ALL,
		ids = table.concat(ids, ","),
		zones = zoneCount,
		skipped = table.concat(skipped, "; "),
	}
end

--- The maps a mode offers, in menu order. The lobby is not one of them: it is
--- where the menu itself lives, and offering it as a destination would let a
--- player deploy to the room they are already in.
---@param mode string
---@return { MapEntry }
function MapDefs.forMode(mode: string): { MapEntry }
	local out: { MapEntry } = {}
	for _, map in MapDefs.ALL :: { MapEntry } do
		if map.Mode == mode and not map.IsLobby then
			table.insert(out, map)
		end
	end
	return out
end

--- The lobby, if the place has one.
---@return MapEntry?
function MapDefs.lobby(): MapEntry?
	for _, map in MapDefs.ALL :: { MapEntry } do
		if map.IsLobby then
			return map
		end
	end
	return nil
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
