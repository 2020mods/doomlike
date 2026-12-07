--!strict

--[=[
	MAP SERVICE -- the server's half of "load this map".

	The client's menu chooses a map and asks; this module builds it. The split
	matters for one reason only, and it is not tidiness: geometry must be built
	ONCE and replicated, not built per-client. A client that generated its own
	map would have a collision world that agreed with its own rendering and with
	nobody else's, and every desync bug in a multiplayer game starts exactly
	there.

	WHAT IT BUILDS WITH.

	The same MapBuilder the offline tests and the Command Bar use. There is no
	second code path for "the real one" -- which is the reason the build report
	proves something about the game rather than about a preview.

	HOW IT GETS ITS DEPENDENCIES NOW.

	It used to walk the Explorer:

	    local mapsFolder = shared:WaitForChild("maps")
	    local MapDefs = require(mapsFolder:WaitForChild("MapDefs"))

	That is a dependency on the LAYOUT, not on the modules. The module now names
	what it needs and the manager hands it over, which is also what lets the
	manager report a missing map module before the server ever accepts a request.

	WHY A REMOTE AND NOT A PLACE FILE.

	The place can be completely empty, which is a feature: nothing to fight, no
	Baseplate, no stray geometry. The first map arrives when the player picks
	one. That also means the same place runs every map, and a map bug is a data
	bug rather than a place bug.
]=]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local MapService = {
	Name = "MapService",
	--[=[
		THE MAP MODULES ARE DEPENDENCIES, NOT REQUIRE CALLS.

		The manager resolves these before Init, so a missing or broken map module
		is a startup failure with a name, not a nil index on the first deploy.
	]=]
	Dependencies = { "MapDefs", "MapBuilder", "MapInstancer", "MapReport" },
}

local defs: any
local builder: any
local instancer: any
local report: any

local currentMapId: string? = nil
local loadMap: RemoteFunction? = nil
local connection: RBXScriptConnection? = nil

local function playerCount(): number
	return #Players:GetPlayers()
end

--[=[
	ONE MAP AT A TIME, AND ONLY ONE PLAYER MAY DECIDE WHICH.

	Two players pressing "deploy" at once would otherwise race: both build, the
	second destroys the first, and the first player is left standing in a map
	that no longer exists. This is not hypothetical -- it is the first thing
	that happens the first time two people test together.

	The simple rule that avoids the whole class: the map does not change while
	anyone is standing in a map. The request is refused with a reason the player
	can read, which is better than a silent no-op.
]=]
local function handleRequest(player: Player, mapId: any): (boolean, string)
	if type(mapId) ~= "string" then
		return false, "map id must be a string"
	end

	local map = defs.get(mapId)
	if not map then
		local known: { string } = {}
		for _, candidate in defs.ALL do
			table.insert(known, candidate.Id)
		end
		return false, string.format("no map called %q; known maps: %s", mapId, table.concat(known, ", "))
	end

	if currentMapId and currentMapId ~= mapId and playerCount() > 1 then
		return false, string.format(
			"%s is already loaded and there is more than one player; one map at a time",
			currentMapId
		)
	end

	local ok, result = pcall(function()
		local plan = builder.build(map)
		--[=[
			A map with problems is REFUSED, not built with a warning.

			Every problem code is a geometry fault that makes the map unplayable
			in a specific way: a step nobody can climb, a gap nobody can cross,
			a room nobody can enter. Building it anyway produces a play-test
			report about the map's layout, which is wasted work -- the fault is
			already known and already named.
		]=]
		if #plan.Problems > 0 then
			return plan
		end
		instancer.clear()
		instancer.instantiate(plan, map.BuildStamp)
		return plan
	end)

	if not ok then
		warn(string.format("[godlike map] building %s failed: %s", mapId, tostring(result)))
		return false, string.format("building %s raised an error; see the server Output", mapId)
	end

	local plan = result :: any
	if #plan.Problems > 0 then
		warn(string.format("[godlike map] %s has %d problem(s) and will not be loaded", mapId, #plan.Problems))
		print(report.text(plan))
		return false, string.format("%s has %d geometry problem(s); the report is in the server Output", mapId, #plan.Problems)
	end

	currentMapId = mapId
	print(string.format(
		"[godlike map] %s built for %s: %d parts, %d rooms",
		mapId,
		player.Name,
		#plan.Parts,
		#plan.Rooms
	))
	print(report.text(plan))

	--[=[
		Respawn everyone on the new map.

		A player who was standing where the new map's wall now is would be
		inside geometry, and the movement core would spend its first seconds
		trying to unstick a hull from a solid -- which is the exact failure the
		collision adapter's spawn unstick exists for, but there is no reason to
		provoke it.
	]=]
	for _, other in Players:GetPlayers() do
		local character = other.Character
		if character then
			task.defer(function()
				other:LoadCharacter()
			end)
		end
	end

	return true, string.format("%s loaded", mapId)
end

--[=[
	FIRST SPAWN.

	Servers are not supposed to drop a player into an empty world with no floor:
	Roblox places them at the default spawn height and they fall until the death
	plane. Until a map is chosen, the player is held where they are and the menu
	is the only thing on screen.

	The menu is client-side, so the server cannot know when it closes -- but it
	does know when a map loads, and that is the moment movement should start.
	Until then the character is anchored in place above the origin.
]=]
local function holdPlayer(player: Player)
	local character = player.Character or player.CharacterAdded:Wait()
	local root = character:WaitForChild("HumanoidRootPart", 5)
	if not root then
		return
	end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if humanoid then
		humanoid.WalkSpeed = 0
	end
	if currentMapId then
		return
	end
	--[=[
		No map yet: hold the body on nothing, visibly.

		This is deliberately obvious rather than subtle -- a player floating in
		the void with a menu on top reads as "the game has not started", which
		is true. A player standing on an invisible floor reads as a bug.
	]=]
	if root:IsA("BasePart") then
		root.Anchored = true
		root.CFrame = CFrame.new(0, 50, 0)
	end
end

function MapService.Init(_self: any, manager: any)
	defs = manager:get("MapDefs")
	builder = manager:get("MapBuilder")
	instancer = manager:get("MapInstancer")
	report = manager:get("MapReport")
end

function MapService.Start(_self: any, _manager: any)
	--[=[
		THE REMOTE IS CREATED HERE, NOT STORED IN THE PLACE.

		Same reasoning as the maps: a RemoteFunction in a place file is a thing
		that exists or does not, and its absence is a runtime error three layers
		away. A RemoteFunction made by the module that owns it cannot be missing.
	]=]
	local existing = ReplicatedStorage:FindFirstChild("GodlikeLoadMap")
	if existing then
		existing:Destroy()
	end
	local remote = Instance.new("RemoteFunction")
	remote.Name = "GodlikeLoadMap"
	remote.Parent = ReplicatedStorage
	loadMap = remote

	remote.OnServerInvoke = handleRequest

	for _, player in Players:GetPlayers() do
		task.spawn(holdPlayer, player)
	end
	connection = Players.PlayerAdded:Connect(function(player)
		task.spawn(holdPlayer, player)
	end)

	print("[godlike map] MapService ready; waiting for the menu to choose a map")
end

function MapService.Stop(_self: any, _manager: any)
	if connection then
		connection:Disconnect()
		connection = nil
	end
	if loadMap then
		loadMap.OnServerInvoke = nil
		loadMap:Destroy()
		loadMap = nil
	end
end

function MapService.Debug(_self: any, _manager: any): { [string]: any }
	return {
		currentMap = currentMapId or "(none)",
		remote = if loadMap then "ready" else "missing",
		players = playerCount(),
	}
end

return MapService
