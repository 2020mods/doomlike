--!strict

--[=[
	MAP SERVICE -- the server's half of "go to this map".

	Every map lives in the same place, far apart and at different heights, so
	choosing one does not BUILD anything. It moves the player. That is the whole
	of this module, and it is the reason a new map costs a row in MapDefs
	instead of a geometry definition.

	WHAT IT REPLACED

	The old service planned parts, made them, printed a report about what it had
	done, and respawned everyone so they landed inside the new geometry. All of
	that is gone with the builder. What is left is one CFrame per map and the
	coordinate that belongs to it.

	WHY THE SERVER AND NOT THE CLIENT

	Teleporting is authoritative: a client that moved its own character would
	have the server snap it back on the next replication, and every desync bug
	in a multiplayer game starts exactly there. The client asks, the server
	moves, and the client hears the answer.

	WHY A REMOTE AND NOT A PLACE FILE

	The place can be completely empty. Nothing has to be pre-built into it, no
	spawn markers have to be maintained, and the first map arrives when the
	player picks one. A RemoteFunction made by the module that owns it cannot be
	missing; a RemoteFunction that lives in a place file is a thing that exists
	or does not, and its absence is a runtime error three layers away.
]=]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local MapService = {
	Name = "MapService",
	-- The map LIST is a dependency: the manager resolves it before Init, so a
	-- missing registry is a startup failure with a name rather than a nil index
	-- on the first deploy.
	Dependencies = { "MapDefs" },
}

local defs: any = nil

local currentMapId: string? = nil
local loadMap: RemoteFunction? = nil
local connection: RBXScriptConnection? = nil

local function playerCount(): number
	return #Players:GetPlayers()
end

--- Move one player's character to a map's spawn, keeping their feet on it.
---@param player Player
---@param spawn CFrame
local function place(player: Player, spawn: CFrame)
	local character = player.Character
	if not character then
		--[=[
			LoadCharacter IS ASYNCHRONOUS, AND IT NILS THE OLD BODY.

			`player:LoadCharacter()` spawns a new character on a LATER frame, so
			reading `player.Character` on the next line gives nil -- and the
			original code returned here, silently. The player pressed deploy,
			the menu closed, and they stayed exactly where they were. The wait
			below is the whole fix: it blocks until the new body exists.
		]=]
		player:LoadCharacter()
		character = player.CharacterAdded:Wait()
	end
	if not character then
		return
	end
	-- A respawned character needs a moment before its parts exist; the
	-- HumanoidRootPart wait below covers the rest.
	character:WaitForChild("Humanoid")

	local root = character:FindFirstChild("HumanoidRootPart") :: BasePart?
	if not root then
		-- CharacterAdded fires before the root exists, so wait for it rather
		-- than teleporting a model with nowhere to put the offset.
		root = character:WaitForChild("HumanoidRootPart", 5) :: BasePart?
	end
	if not root then
		return
	end

	--[=[
		PivotTo, NOT CFrame ON THE ROOT.

		Setting `root.CFrame` moves one part and leaves the rest of the R6 body
		where it was, which welds the character back into a pretzel. PivotTo
		moves the model as a whole, and it is the documented way to teleport.
	]=]
	character:PivotTo(spawn)

	-- An anchored root is how the opening hold keeps a player still; a teleport
	-- is the moment that stops being true.
	if root.Anchored then
		root.Anchored = false
	end

	--[=[
		THE HOLD SETS WalkSpeed = 0 AND NOTHING PUT IT BACK.

		`holdPlayer` freezes the body while the menu is up, which is right. But
		the only code that would have unfrozen it was a respawn -- and a
		teleport does not respawn anyone. The player arrived at their map and
		could not walk, which reads as "the movement code is broken" and is
		actually one number set in a different file.
	]=]
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if humanoid and humanoid.WalkSpeed == 0 then
		humanoid.WalkSpeed = 16
	end
end

--[=[
	ONE MAP AT A TIME, AND ONLY ONE PLAYER MAY DECIDE WHICH.

	Two players pressing "deploy" at once would otherwise race: both move, and
	the second one's arrival leaves the first stranded on a plot the menu says
	is no longer current. This is not hypothetical -- it is the first thing that
	happens the first time two people test together.

	The simple rule that avoids the whole class: the map does not change while
	someone else is standing in a map. The request is refused with a reason the
	player can read, which is better than a silent no-op.
]=]
local function handleRequest(player: Player, mapId: any): (boolean, string)
	if type(mapId) ~= "string" then
		return false, "map id must be a string"
	end

	--[=[
		THE LIST IS THE PLACE, SO RE-READ IT.

		Maps are folders in Workspace, and Workspace is live: a map added by a
		teammate while the server is running is a map, and a request for it must
		find it. The scan is one GetChildren plus a bounding box per map -- the
		kind of cost that is invisible next to teleporting a player.

		Reading a cached list instead is how "the menu shows MAP05 but the
		server says no such map" happens: the two snapshots were taken minutes
		apart and nobody wrote down when.
	]=]
	defs.refresh()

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

	--[=[
		EVERYONE IN THE SAME MAP, AND NOT BECAUSE THEY ASKED.

		The players are already standing in the shared world; a new arrival must
		not end up on a plot nobody else is on, or the session splits in two.
		The player who asked moves to their choice, and the rest follow.

		EACH ON ITS OWN THREAD. `place` waits for a CharacterAdded when it has to
		respawn someone, and a wait inside this loop is a wait for everyone
		behind it. A slow spawn then costs that player's latency and nothing
		else. The map is recorded as current BEFORE the moves, so a second
		request arriving during the wait is refused rather than racing.
	]=]
	currentMapId = mapId
	for _, other in Players:GetPlayers() do
		task.spawn(place, other, map.Spawn)
	end

	print(string.format(
		"[godlike map] %s (%s) for %d player(s): %d, %d, %d",
		mapId,
		map.NameRu,
		playerCount(),
		math.floor(map.Spawn.X),
		math.floor(map.Spawn.Y),
		math.floor(map.Spawn.Z)
	))

	return true, string.format("%s loaded", mapId)
end

--[=[
	FIRST SPAWN.

	Servers are not supposed to drop a player into an empty world with no floor:
	Roblox places them at the default spawn height and they fall until the death
	plane. Until a map is chosen, the player is held where they are and the menu
	is the only thing on screen.

	The menu is client-side, so the server cannot know when it closes -- but it
	does know when a map is chosen, and that is the moment movement should
	start. Until then the character is anchored in place above the origin.
]=]
local function holdPlayer(player: Player)
	local character = player.Character or player.CharacterAdded:Wait()
	local root = character:WaitForChild("HumanoidRootPart", 5) :: BasePart?
	if not root then
		return
	end
	--[=[
		AND IF A MAP IS ALREADY CHOSEN, PUT THEM IN IT.

		The zero below used to be set BEFORE this test, so a player who joined
		after someone else had picked a map arrived with WalkSpeed = 0 and no
		teleport to unfreeze them -- permanently stuck, with the menu gone.
		The order matters: decide where they belong first, freeze second, and
		only when they are actually waiting.
	]=]
	if currentMapId then
		local map = defs.get(currentMapId)
		if map then
			place(player, map.Spawn)
		end
		return
	end

	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if humanoid then
		humanoid.WalkSpeed = 0
	end
	--[=[
		No map yet: hold the body on nothing, visibly.

		This is deliberately obvious rather than subtle -- a player floating in
		the void with a menu on top reads as "the game has not started", which
		is true. A player standing on an invisible floor reads as a bug.
	]=]
	root.Anchored = true
	root.CFrame = CFrame.new(0, 50, 0)
end

function MapService.Init(_self: any, manager: any)
	defs = manager:get("MapDefs")
end

function MapService.Start(_self: any, _manager: any)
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

	--[=[
		SAY WHAT WAS FOUND, NOT JUST HOW MANY.

		"0 maps" is a fact with no next step. Every reason it can be zero is
		visible from here, so print them: the folders that exist, the ones that
		looked like maps but could not be used and why, and whether Workspace
		has anything in it at all. The alternative is a person staring at a
		Workspace full of geometry while the menu says there are no maps.
	]=]
	local ids: { string } = {}
	for _, map in defs.ALL do
		table.insert(ids, map.Id)
	end

	local nonEmpty = 0
	local names: { string } = {}
	for _, child in workspace:GetChildren() do
		nonEmpty += 1
		if #names < 12 then
			table.insert(names, string.format("%s (%s)", child.Name, child.ClassName))
		end
	end

	print(string.format(
		"[godlike map] MapService ready; %d maps [%s], %d folder(s) in Workspace [%s]",
		#defs.ALL,
		table.concat(ids, ", "),
		nonEmpty,
		table.concat(names, ", ")
	))

	if #defs.SKIPPED > 0 then
		for _, skip in defs.SKIPPED do
			warn(string.format(
				"[godlike map] %s was skipped: %s. A map needs a SpawnLocation, or at least one Part to put a player above",
				skip.Name,
				skip.Reason
			))
		end
	end

	if #defs.ALL == 0 and #defs.SKIPPED == 0 then
		warn("[godlike map] no MAPnn folder found in Workspace. Name the map's folder exactly MAP01, MAP02, ... and the menu will list it")
	end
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
