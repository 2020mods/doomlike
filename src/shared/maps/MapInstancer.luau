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
---
--- Matches by PREFIX, because `buildAll` gives each map its own folder
--- (`GodlikeMap_MAP01`, `GodlikeMap_MAP02`, ...). Clearing only the exact
--- `GodlikeMap` name would leave every island standing and the next build
--- would stack a second survey on top of the first.
function MapInstancer.clear()
	local prefix = MapInstancer.FOLDER_NAME
	for _, child in workspace:GetChildren() do
		if child.Name == prefix or string.sub(child.Name, 1, #prefix + 1) == prefix .. "_" then
			child:Destroy()
		end
	end
end

--- Create the Instances for a plan and parent them under a fresh folder.
---@param plan MapBuilder.Plan
---@param stamp string
---@param offset Vector3?  shifts every part, so several maps can share the world
---@param folderName string?  defaults to FOLDER_NAME
---@return Model
function MapInstancer.instantiate(plan: MapBuilder.Plan, stamp: string, offset: Vector3?, folderName: string?): Model
	local shift = offset or Vector3.zero
	local folder = Instance.new("Model")
	folder.Name = folderName or MapInstancer.FOLDER_NAME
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
		part.CFrame = planned.CFrame + shift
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
		) + shift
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

--[=[
	BUILD EVERY MAP IN ONE COMMAND.

	THE REQUEST, AND WHY THE OBVIOUS IMPLEMENTATION IS WRONG.

	"One command that builds all the maps at once."

	`build` destroys the previous map before installing the next one -- which is
	correct for playing, because two maps in the same coordinate space means the
	player can walk out of one into the other. So `for id in ids() do build(id)
	end` leaves exactly one map standing. That is not "build all", it is "build
	the last one, three times slowly".

	What is actually wanted is a survey: every level laid out at once so a person
	can fly around and see what exists. That needs SPACE between them, not
	replacement. Each map gets its own folder and its own island, laid along +X
	with a gap wide enough that no map's geometry can reach its neighbour.

	THE GAP IS COMPUTED, NOT GUESSED.

	Each map's plan already knows its own extent: `MapBuilder.build` produces a
	room list with origins and sizes, so the footprint is knowable before a
	single Part exists. Using a fixed guess like 500 studs would silently break
	the day a map grows. Instead the widest room of each map is measured and the
	next island starts past it, plus a margin to walk between.

	LAYOUT ALONG X, NOT Z.

	Every map is built southward from its spawn (-Z), and the plan's own length
	is along Z. Laying the islands along X means each map keeps its internal
	orientation -- you can compare them side by side, facing the same way,
	instead of finding one facing you and one facing away.
]=]

--- The extent of a plan's rooms, in studs, as (minX, maxX, minZ, maxZ).
local function planBounds(plan: MapBuilder.Plan): (number, number, number, number)
	local minX, maxX = math.huge, -math.huge
	local minZ, maxZ = math.huge, -math.huge
	for _, room in plan.Rooms do
		minX = math.min(minX, room.Origin[1])
		maxX = math.max(maxX, room.Origin[1] + room.Size[1])
		minZ = math.min(minZ, room.Origin[3])
		maxZ = math.max(maxZ, room.Origin[3] + room.Size[2])
	end
	if minX == math.huge then
		return 0, 0, 0, 0
	end
	return minX, maxX, minZ, maxZ
end

--- Build every map, side by side, each under its own folder. The workspace is
--- cleared first, so running it twice does not double the world.
---@param verbose boolean?
---@return string
function MapInstancer.buildAll(verbose: boolean?): string
	MapInstancer.clear()

	local ids = MapInstancer.ids()
	if #ids == 0 then
		return "[godlike map] there are no maps to build"
	end

	local lines: { string } = {}
	table.insert(lines, string.format("[godlike map] building all %d maps side by side", #ids))
	table.insert(lines, "")

	--[=[
		FIRST PASS: plan everything and measure it.

		No Instances are created yet, so a map that is broken fails here, before
		the workspace has been touched at all. A half-built survey (three maps
		in, one error out) is harder to reason about than a clean refusal.
	]=]
	type Entry = { map: MapKit.MapDef, plan: MapBuilder.Plan, width: number }
	local entries: { Entry } = {}
	local problems: { string } = {}

	for _, id in ids do
		local map = MapDefs.get(id)
		if not map then
			table.insert(problems, string.format("%s: not in the registry", id))
			continue
		end
		local ok, plan = pcall(MapBuilder.build, map)
		if not ok then
			table.insert(problems, string.format("%s: the builder failed -- %s", id, tostring(plan)))
			continue
		end
		local minX, maxX = planBounds(plan :: MapBuilder.Plan)
		local width = math.max(maxX - minX, 1)
		table.insert(entries, { map = map, plan = plan :: MapBuilder.Plan, width = width })
	end

	if #problems > 0 then
		table.insert(lines, "[godlike map] REFUSED: nothing was built, because these plans are broken:")
		for _, problem in problems do
			table.insert(lines, "  - " .. problem)
		end
		return table.concat(lines, "\n")
	end

	--[=[
		SECOND PASS: place and build.

		The cursor starts at 0 and advances by the width of each map plus a
		margin. The margin is 24 studs -- wider than the widest corridor in the
		kit, so two islands can never touch and the player can walk the gap to
		compare them.

		Each map's own origin is subtracted from the shift, so every island
		begins at the cursor regardless of where its author put world origin.
	]=]
	local MARGIN = 24
	local cursor = 0
	local totalParts = 0

	for _, entry in entries do
		local minX, maxX, minZ, maxZ = planBounds(entry.plan)
		local shift = Vector3.new(cursor - minX, 0, -(minZ + maxZ) / 2)
		local folderName = string.format("%s_%s", MapInstancer.FOLDER_NAME, entry.map.Id)
		local folder = MapInstancer.instantiate(entry.plan, entry.map.BuildStamp, shift, folderName)

		local partCount = 0
		for _, child in folder:GetChildren() do
			if child:IsA("BasePart") and not child:IsA("SpawnLocation") then
				partCount += 1
			end
		end
		totalParts += partCount

		table.insert(
			lines,
			string.format(
				"  %-10s %-22s %3d parts  %2d rooms  x = %6.0f .. %6.0f  z = %6.0f .. %6.0f",
				entry.map.Id,
				entry.map.NameRu,
				partCount,
				#entry.plan.Rooms,
				cursor,
				cursor + entry.width,
				minZ,
				maxZ
			)
		)

		cursor += entry.width + MARGIN

		if verbose then
			for _, reportLine in MapReport.lines(entry.plan, { Verbose = true }) do
				table.insert(lines, "      " .. reportLine)
			end
		end
	end

	table.insert(lines, "")
	table.insert(lines, string.format("[godlike map] %d maps, %d parts, %d studs end to end", #entries, totalParts, cursor - MARGIN))
	table.insert(lines, "[godlike map] each map is its own folder: " .. table.concat(
		(function()
			local names: { string } = {}
			for _, entry in entries do
				table.insert(names, string.format("%s_%s", MapInstancer.FOLDER_NAME, entry.map.Id))
			end
			return names
		end)(),
		", "
	))
	table.insert(lines, "[godlike map] this is a SURVEY, not a playfield -- clear() removes it")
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

	--[=[
		"*" MEANS EVERY MAP.

		A command that builds one map cannot answer "build all the maps", and
		making the caller write a for-loop in the Command Bar defeats the point
		of shipping an invocation. The wildcard is on the SAME entry point, so
		there is one function to remember and one line to paste.
	]=]
	local call: string
	if mapId == "*" or mapId == "ALL" then
		call = string.format("require(game.%s).buildAll(", path)
		if verbose then
			call ..= "true"
		end
		call ..= ")"
	else
		call = string.format('require(game.%s).build("%s"', path, mapId)
		if verbose then
			call ..= ", true"
		end
		call ..= ")"
	end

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
		"  -- ALL maps at once, side by side (this is the one you want)",
		"  require(game.ReplicatedStorage.GodlikeShared.maps.MapInstancer).buildAll()",
		"",
		"  -- one map (edit mode writes it into the place file)",
		'  require(game.ReplicatedStorage.GodlikeShared.maps.MapInstancer).build("MAP01")',
		"",
		"  -- one map, with every part listed",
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
