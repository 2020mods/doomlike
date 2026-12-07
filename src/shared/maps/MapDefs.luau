--!strict

--[=[
	THE MAP LIST, READ FROM THE PLACE.

	The maps live in Workspace as folders named MAP01, MAP02, ... and this file
	LISTS THEM. It does not decide them. A folder that does not exist is not a
	map; a folder that does exist is, and the menu, the server and the teleport
	all read the same list.

	WHAT IT REPLACED

	Ten rows written in this file, each with a coordinate produced by a `plot()`
	function -- 4000 studs apart, every third one 500 studs higher. That was
	necessary when the maps were generated, because something had to place them.
	It is not necessary now: the maps are in the place, and a second copy of
	their positions can only disagree with the real ones.

	WHAT A MAP NEEDS

	    Id        the folder's Name -- "MAP01", "MAP02"; sorting the Names sorts
	              the list, so MAP10 comes after MAP09 rather than after MAP01
	    NameRu    a title the menu shows
	    Mode      "Campaign" or "Parkour"
	    BlurbRu   one line under the name
	    Spawn     where a player is put when this map is chosen

	THE TITLE COMES FROM THE PLACE TOO, IF IT IS THERE

	A StringValue named "Title" inside the folder, or a String attribute of the
	same name, becomes NameRu. A StringValue "Blurb" does the same for BlurbRu.
	Without them the id is the title, which is honest: a folder called MAP03
	shows as MAP03 rather than as an invented name.

	A MODE WITHOUT A MARKER IS CAMPAIGN

	A folder is a campaign map unless it says otherwise. `Mode` as a String
	attribute or a StringValue is the one thing to set for a parkour course.

	WHERE THE PLAYER ARRIVES

	The map's own SpawnLocation, if it has one -- that is what a SpawnLocation is
	for, and the person building the map has already placed it. Failing that,
	the top centre of the folder's bounding box, five studs up. Falling onto the
	roof of a map is obvious; arriving at the origin and walking around inside
	nothing is not.

	WHY THE CLIENT CAN READ IT

	Workspace replicates: the folders are in the client's Workspace too, with
	their names and their children. So the menu builds its list from the same
	place the server teleports to, and neither is a copy of the other.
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
	WHICH FOLDERS COUNT.

	MAP01..MAP99, exactly. A folder called "Map01", "MAP1" or "MAP01 copy" is
	not a map and must not appear in the menu -- and the reason to be strict is
	that a loose pattern would happily include the developer's scratch folder
	and teleport players into it.
]=]
local ID_PATTERN = "^MAP%d%d$"

local MapDefs = {
	Name = "MapDefs",
	Dependencies = {},
}

--- Every map, sorted by id. Filled by Init from Workspace.
MapDefs.ALL = {} :: { MapEntry }

--- How many map folders were found but not listed, and why. Filled by Init.
MapDefs.SKIPPED = {} :: { { Name: string, Reason: string } }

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

--- The map's SpawnLocation, or the top of its bounding box, or nothing.
---@param folder Instance
---@param id string
---@return CFrame?, string?
local function spawnOf(folder: Instance, id: string): (CFrame?, string?)
	--[=[
		A SpawnLocation IN THE MAP WINS.

		It is the thing the builder placed to say "players start here", it
		replicates, and reading it costs one descendant search. Searching
		descendants rather than children because maps are built as
		Model-in-folder more often than not.
	]=]
	for _, descendant in folder:GetDescendants() do
		if descendant:IsA("SpawnLocation") then
			local part = descendant :: any
			local cf = part.CFrame
			if cf then
				return (cf + Vector3.new(0, 3, 0)) :: CFrame, nil
			end
		end
	end

	--[=[
		NO MARKER: THE TOP OF THE MAP.

		Every BasePart inside the folder contributes to a bounding box, and the
		player is put above the middle of it. `GetBoundingBox` would be fewer
		lines but it works on a Model, and a map may be a folder with several
		models in it -- the union is what is wanted here either way.
	]=]
	local minX, minY, minZ = math.huge, math.huge, math.huge
	local maxX, maxY, maxZ = -math.huge, -math.huge, -math.huge
	local found = false

	for _, descendant in folder:GetDescendants() do
		if descendant:IsA("BasePart") then
			local part = descendant :: any
			local position, size = part.Position, part.Size
			if position and size then
				found = true
				minX = math.min(minX, position.X - size.X / 2)
				maxX = math.max(maxX, position.X + size.X / 2)
				minY = math.min(minY, position.Y - size.Y / 2)
				maxY = math.max(maxY, position.Y + size.Y / 2)
				minZ = math.min(minZ, position.Z - size.Z / 2)
				maxZ = math.max(maxZ, position.Z + size.Z / 2)
			end
		end
	end

	if not found then
		return nil, "no SpawnLocation and no parts to put a player above"
	end

	local centre = Vector3.new((minX + maxX) / 2, maxY + 5, (minZ + maxZ) / 2)
	return CFrame.new(centre) :: CFrame, nil
end

--- Build one row from one folder, or say why it cannot be a map.
---@param folder Instance
---@return MapEntry?, string?
local function readMap(folder: Instance): (MapEntry?, string?)
	local id = folder.Name
	if not string.match(id, ID_PATTERN) then
		return nil, "not a map id (expected MAP01..MAP99)"
	end

	local spawn, spawnProblem = spawnOf(folder, id)
	if not spawn then
		return nil, spawnProblem or "no spawn"
	end

	local mode = textOf(folder, "Mode")
	if mode ~= "Parkour" then
		-- Anything that is not an explicit parkour marker is campaign. A typo
		-- in the marker must not silently drop a map out of the campaign list.
		mode = "Campaign"
	end

	return {
		Id = id,
		NameRu = textOf(folder, "Title") or id,
		BlurbRu = textOf(folder, "Blurb") or "",
		Mode = mode :: Mode,
		Spawn = spawn,
	}, nil
end

--- Scan Workspace for map folders, in id order.
---@param root Instance?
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
			table.insert(MapDefs.SKIPPED, { Name = folder.Name, Reason = problem or "unknown" })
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
	return {
		maps = #MapDefs.ALL,
		ids = table.concat(ids, ","),
		skipped = table.concat(skipped, "; "),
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
