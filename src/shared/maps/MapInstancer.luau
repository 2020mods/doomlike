--!strict

--[=[
	PLAN TO PARTS.

	The one place in the map pipeline that creates Instances. Everything above
	it -- the format, the builder, the report -- is plain data and can be tested
	offline. This module is deliberately thin for exactly that reason: the less
	code touches Instances, the less code has to be verified by clicking.

	HOW IT IS USED.

	From the Command Bar, which is how maps are previewed and flown around:

	    require(game.ReplicatedStorage.GodlikeShared.maps.MapInstancer)
	        .buildFromCommandBar("MAP01")

	That destroys the previously built map, builds the requested one, and
	prints the report. Nothing is saved into the place file by this: the map
	lives in the repository as data, and the preview is a preview.

	WHY NOT AN AUTO-BUILDER SCRIPT.

	The old arena built itself on the server on every Play. That was right for a
	physics test rig and wrong for a real map: it made the place file a cache of
	generated content, so "what is in this level" had two answers that could
	disagree. Now the data is the answer, and the workspace copy is disposable.
]=]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local MapKit = require(script.Parent.MapKit)
local MapBuilder = require(script.Parent.MapBuilder)
local MapDefs = require(script.Parent.MapDefs)
local MapReport = require(script.Parent.MapReport)

local MapInstancer = {}

--- The folder every built map lives in. One at a time: two maps in the
--- workspace at once means the collision adapter sees both and the player can
--- walk from one into the other.
MapInstancer.FOLDER_NAME = "GodlikeMap"

--- Destroy whatever was built before. Safe when nothing was.
function MapInstancer.clear()
	local existing = workspace:FindFirstChild(MapInstancer.FOLDER_NAME)
	if existing then
		existing:Destroy()
	end
end

--- Create the Instances for a plan and parent them under a fresh folder.
---@param plan MapBuilder.Plan
---@param stamp string
---@return Model
function MapInstancer.instantiate(plan: MapBuilder.Plan, stamp: string): Model
	local folder = Instance.new("Model")
	folder.Name = MapInstancer.FOLDER_NAME
	folder:SetAttribute("MapId", plan.MapId)
	folder:SetAttribute("BuildStamp", stamp)
	folder:SetAttribute("Mode", plan.Mode)

	--[=[
		PERSISTENT, for the reason the old arena was: with StreamingEnabled the
		client can be handed a floor with holes in it, and the movement core
		builds its collision world from what the client can see. A Persistent
		model is replicated as a unit before the player spawns and is never
		streamed out, which removes the race entirely.
	]=]
	pcall(function()
		folder.ModelStreamingMode = Enum.ModelStreamingMode.Persistent
	end)

	for _, planned in plan.Parts do
		local style = MapKit.SURFACES[planned.Style] or MapKit.SURFACES.floor
		local part = Instance.new("Part")
		part.Name = planned.Name
		part.Size = Vector3.new(planned.Size[1], planned.Size[2], planned.Size[3])
		part.CFrame = planned.CFrame
		part.Anchored = true
		part.CanCollide = planned.CanCollide
		part.CanQuery = true
		part.TopSurface = Enum.SurfaceType.Smooth
		part.BottomSurface = Enum.SurfaceType.Smooth
		part.Color = style.Color
		part.Material = style.Material
		part.Reflectance = style.Reflectance
		--[=[
			The purpose goes on the part itself.

			In the Explorer a part is a name and a size; three weeks later nobody
			remembers which of the four identical wall pieces is the one that
			must stay solid for the crawl to work. The attribute costs nothing
			and answers that question where it is asked.
		]=]
		part:SetAttribute("Purpose", planned.Purpose)
		part:SetAttribute("MapKind", planned.Kind)
		if planned.RoomId then
			part:SetAttribute("Room", planned.RoomId)
		end
		part.Parent = folder
	end

	--[=[
		A spawn is needed or the player is dropped from the sky by Roblox's own
		rules. Placed on the first room's floor, at its centre, facing the map's
		interior (-Z is north, and every map is built southward from the spawn).
	]=]
	local firstRoom = plan.Rooms[1]
	if firstRoom then
		local spawn = Instance.new("SpawnLocation")
		spawn.Name = "MapSpawn"
		spawn.Size = Vector3.new(6, 1, 6)
		spawn.CFrame = CFrame.new(
			firstRoom.Origin[1] + firstRoom.Size[1] / 2,
			firstRoom.Origin[2] + 0.5,
			firstRoom.Origin[3] + firstRoom.Size[2] / 2
		)
		spawn.Anchored = true
		spawn.CanCollide = false
		spawn.Neutral = true
		spawn.Color = MapKit.SURFACES.spawn.Color
		spawn.Material = MapKit.SURFACES.spawn.Material
		spawn.Parent = folder
	end

	folder.Parent = workspace
	return folder
end

--[=[
	THE COMMAND BAR ENTRY POINT.

	Written to be called with one short line, because a tool that takes a
	paragraph to invoke does not get invoked. Everything optional has a sane
	default:

	    MapInstancer.build("MAP01")              -- preview one map
	    MapInstancer.build("MAP01", true)        -- ... and print every part
	    MapInstancer.build("PARKOUR01")

	Returns the report text so the caller can decide where it goes.
]=]
---@param mapId string
---@param verbose boolean?
---@return string
function MapInstancer.build(mapId: string, verbose: boolean?): string
	local map = MapDefs.get(mapId)
	if not map then
		local ids: { string } = {}
		for _, candidate in MapDefs.ALL do
			table.insert(ids, candidate.Id)
		end
		return string.format("no map called %q. Known maps: %s", mapId, table.concat(ids, ", "))
	end

	local plan = MapBuilder.build(map)
	MapInstancer.clear()
	MapInstancer.instantiate(plan, map.BuildStamp)

	local lines = MapReport.lines(plan, { Verbose = verbose })
	table.insert(lines, 1, "")
	table.insert(lines, 1, string.format("[godlike map] built %s into Workspace.%s", mapId, MapInstancer.FOLDER_NAME))
	return table.concat(lines, "\n")
end

--- Build every map and report, without touching the workspace. For a quick
--- "is anything broken" from the Command Bar.
---@return string
function MapInstancer.check()
	return MapReport.all(MapDefs.ALL)
end

--- All map ids, for tab completion by a human.
---@return { string }
function MapInstancer.ids(): { string }
	local out: { string } = {}
	for _, map in MapDefs.ALL do
		table.insert(out, map.Id)
	end
	return out
end

--[=[
	THE COMMAND BAR SCRIPT.

	Command Bar is a one-line window: it evaluates one statement and shows the
	result. Everyone I have seen use it -- including me -- pastes a line, watches
	it fail, and then spends ten minutes working out which of the three things
	was wrong: the path, the API, or the execution context.

	So the module ships its own invocation. `MapInstancer.commandBar("MAP01")`
	returns the text a person can paste, with the correct path already resolved
	from where this module actually is:

	    require(game.ReplicatedStorage.GodlikeShared.maps.MapInstancer).build("MAP01")

	Built from `script:GetFullName()` rather than hard-coded, because a hard-coded
	path is a second copy of the project layout that drifts the moment anything
	moves -- and it would be my own drift, not the reader's.

	ONE CAVEAT THAT MATTERS MORE THAN THE SCRIPT ITSELF.

	Command Bar evaluates in EDIT mode by default and in the Play-mode context if
	you switch it. This builder works in both, but the workspace it writes to is
	different:

	  * Edit mode -- the parts are saved into the place file. That is how an
	    authored map gets committed.
	  * Play mode -- the parts are transient and vanish when the play-test ends.
	    Good for inspecting geometry, useless if you forget and lose the work.

	The returned text says which mode it is, so the answer is in the same line
	rather than in a surprise an hour later.
]=]
---@param mapId string
---@param verbose boolean?
---@return string
function MapInstancer.commandBar(mapId: string, verbose: boolean?): string
	local path = script:GetFullName()
	local call = string.format('require(game.%s).build("%s"', path, mapId)
	if verbose then
		call ..= ", true"
	end
	call ..= ")"

	local running = RunService:IsRunning()
	local where = if running
		then "PLAY MODE: the parts are transient and vanish with the play-test"
		else "EDIT MODE: the parts are written into the place file"

	return string.format("%s\n-- %s", call, where)
end

--- The whole command bar helper, for pasting into a fresh session.
---@return string
function MapInstancer.help(): string
	local ids = table.concat(MapInstancer.ids(), ", ")
	return table.concat({
		"[godlike map] paste into the Command Bar:",
		"",
		"  -- build a map (edit mode writes it into the place)",
		'  require(game.ReplicatedStorage.GodlikeShared.maps.MapInstancer).build("MAP01")',
		"",
		"  -- same, with every part listed",
		'  require(game.ReplicatedStorage.GodlikeShared.maps.MapInstancer).build("MAP02", true)',
		"",
		"  -- verify every map without touching the workspace",
		"  require(game.ReplicatedStorage.GodlikeShared.maps.MapInstancer).check()",
		"",
		"  -- what can be built",
		"  require(game.ReplicatedStorage.GodlikeShared.maps.MapInstancer).ids()",
		"",
		"  maps: " .. ids,
		"",
		"[godlike map] verbosity: build(id, true) prints every planned part with its purpose.",
	}, "\n")
end

return MapInstancer
