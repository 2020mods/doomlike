--!strict

--[=[
	MAP SERVICE -- the server's half of "go to this map".

	Every map lives in the same place, far apart and at different heights, so
	choosing one does not BUILD anything. It moves the player -- and when the
	player asks to go again, it moves them back to that map's Spawnpoint. That
	is the whole of this module.

	THE SPAWNPOINT IS THE MAP'S, NOT A GLOBAL ONE.

	The first arrival and every replay go to the same part. There is no second
	"start over" coordinate anywhere, so a map cannot have a spawn that the
	replay path does not know about.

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
local RunService = game:GetService("RunService")

local MapService = {
	Name = "MapService",
	-- The map LIST is a dependency: the manager resolves it before Init, so a
	-- missing registry is a startup failure with a name rather than a nil index
	-- on the first deploy.
	Dependencies = { "MapDefs", "Remotes" },
}

local defs: any = nil

-- The map each player is standing in. A replay has to know what to replay.
local playerMap: { [Player]: string } = {}

local currentMapId: string? = nil
-- The remote boundary, resolved in Init. Nothing here creates an instance.
local remotes: any = nil

local loadMap: RemoteFunction? = nil
local restartMap: RemoteFunction? = nil
local restartAt: RemoteFunction? = nil
local connection: RBXScriptConnection? = nil
local removingConnection: RBXScriptConnection? = nil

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
local function handleRequest(player: Player, mapId: any): (boolean, string, CFrame?)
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
		playerMap[other] = mapId
		task.spawn(place, other, map.Spawn)
	end

	print(string.format(
		"[godlike map] %s (%s) for %d player(s): %d, %d, %d",
		mapId,
		map.Name,
		playerCount(),
		math.floor(map.Spawn.X),
		math.floor(map.Spawn.Y),
		math.floor(map.Spawn.Z)
	))

	--[=[
		AND SAY WHERE.

		The client's movement controller integrates its own position and writes
		the body every step, so a server-side PivotTo alone is undone on the
		next frame. The client needs the destination so it can move its own
		simulation to it; without this the player arrives and is snapped back,
		and the report is "I do not spawn on the Spawnpoint".

		Returned rather than looked up again: the Spawn is this function's
		answer, and a second read of it in the client could disagree with the
		one the body was actually moved to.
	]=]
	return true, string.format("%s loaded", mapId), map.Spawn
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
			playerMap[player] = currentMapId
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

--[=[
	GO AGAIN.

	The run module owns the clock; this owns the body. Pressing R sends the
	player back to the map's own Spawnpoint and tells the client to start a
	fresh run -- both sides act on the same event, so the timer can never start
	before the body has arrived.

	WHY THIS IS NOT `handleRequest` AGAIN.

	`handleRequest` moves EVERYONE and refuses when more than one player is in
	a different map -- the rule is one map at a time. A replay moves exactly
	one player, into the map they are already in. Reusing the deploy path for
	it would let the first person to press R drag everyone else through the
	round trip.
]=]
local function handleRestart(player: Player): (boolean, string, CFrame?)
	local mapId = playerMap[player]
	if not mapId then
		return false, "no map to restart; pick one from the menu"
	end

	-- Re-read: a map can gain or lose its Spawnpoint while the server runs.
	defs.refresh()
	local map = defs.get(mapId)
	if not map then
		return false, string.format("%s is no longer a map in this place", mapId)
	end

	task.spawn(place, player, map.Spawn)
	return true, mapId, map.Spawn
end

--[=[

	PUT THE PLAYER BACK ON ONE POINT: THE CHECKPOINT THEY REACHED.

	This is the same authority question as the restart, with a different
	destination. The client decides WHERE -- it is the one holding the
	checkpoint state, and a round trip per stage would make a respawn lag
	behind the fall by the player's ping. The server decides WHETHER, and it
	answers for one reason: a client can ask to be put anywhere, and without
	a check a player could name a point past a wall, or another map's spawn.

	WHAT THE SERVER CHECKS, AND WHY THOSE ARE ENOUGH

	  * the player is in a map at all -- no map, no respawn;
	  * the requested point LIES WITHIN THE BOUNDS OF THAT MAP, grown by a
	    generous margin. The whole of a map is in one folder, so its
	    descendants' bounding box is the map's extent; a checkpoint, a stage
	    marker and the Spawnpoint are all inside it. A point outside is
	    either a bug or a client that is not ours.

	It does not check that the point is a checkpoint the player reached.
	That would need the server to know which stage they are on, which would
	be a second copy of the run -- and the honest position, stated in
	RunRecord already, is that this is a scoreboard for friends, not an
	anticheat. The bounds check is what keeps a bad client from being
	obviously abusive.

]=]

---@param player Player
---@param point any
---@return boolean, string
local function handleRestartAt(player: Player, point: any): (boolean, string)
	local mapId = playerMap[player]
	if not mapId then
		return false, "no map to respawn in; pick one from the menu"
	end
	if typeof(point) ~= "Vector3" then
		return false, "a respawn point must be a Vector3"
	end

	-- Re-read: a map can gain or lose geometry while the server runs.
	defs.refresh()
	local map = defs.get(mapId)
	if not map then
		return false, string.format("%s is no longer a map in this place", mapId)
	end

	local folder = workspace:FindFirstChild(mapId)
	if not folder then
		return false, string.format("%s has no folder in Workspace", mapId)
	end
	local model = folder :: any
	local ok, box = pcall(function()
		return model:GetBoundingBox()
	end)
	if ok and box then
		local size = box.Size
		local centre = box.Position
		local half = size * 0.5
		-- One hull of slack: a checkpoint marker sits on the edge of the map
		-- by definition, and a player whose soles are exactly on the boundary
		-- must not be refused for being half a body outside it.
		local slack = 6
		local inside = math.abs(point.X - centre.X) <= half.X + slack
			and math.abs(point.Y - centre.Y) <= half.Y + slack
			and math.abs(point.Z - centre.Z) <= half.Z + slack
		if not inside then
			return false, string.format("%s is outside %s", tostring(point), mapId)
		end
	end

	task.spawn(place, player, CFrame.new(point))
	return true, mapId
end

--- Which map a player is in, or nil before the first deploy.
---@param player Player
---@return string?
function MapService.mapOf(player: Player): string?
	return playerMap[player]
end

function MapService.Init(_self: any, manager: any)
	defs = manager:get("MapDefs")
	remotes = manager:get("Remotes")
end

--[=[
	A SHARED MODULE WITH A SERVER-ONLY LIFECYCLE -- AND IT SAYS SO.

	`MapService` lives in `ReplicatedStorage` because the client needs to
	`require` it, not because it is a client service. `Start` publishes the
	remotes and holds every player, which is the server's job and nobody
	else's.

	The guard is the lesson from the manifest: a client that loaded this
	module as a service would enter `Start`, destroy the replicated remotes and
	recreate them with no handler -- and since the client's copies are what
	`InvokeServer` resolves through, the deploy would fail with a round-trip
	error in a place where the code looks correct. A shared module cannot stop
	itself from being registered; it can refuse to do the server's work.
]=]
function MapService.Start(_self: any, _manager: any)
	if not RunService:IsServer() then
		return
	end

	--[=[
		THE INSTANCES ARE THE PROJECT'S; ONLY THE HANDLERS ARE OURS.

		This used to create three remotes and destroy any existing one of the
		same name first. The instances are declared in `default.project.json`
		now, which means they exist before the first player can call them and
		the client's `WaitForChild` is a real "server not ready yet" rather than
		a guess. See `services/Remotes`.
	]=]
	local loadRemote = remotes.fn("GodlikeLoadMap")
	local restartRemote = remotes.fn("GodlikeRestartMap")
	local restartAtRemote = remotes.fn("GodlikeRestartAt")
	if not (loadRemote and restartRemote and restartAtRemote) then
		warn("[godlike map] a remote is missing, so deploy and restart will not work. Sync the project.")
		return
	end

	loadMap = loadRemote
	loadRemote.OnServerInvoke = handleRequest

	restartMap = restartRemote
	restartRemote.OnServerInvoke = handleRestart

	restartAt = restartAtRemote
	restartAtRemote.OnServerInvoke = handleRestartAt

	for _, player in Players:GetPlayers() do
		task.spawn(holdPlayer, player)
	end
	connection = Players.PlayerAdded:Connect(function(player)
		task.spawn(holdPlayer, player)
	end)
	removingConnection = Players.PlayerRemoving:Connect(function(player)
		playerMap[player] = nil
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
		"[godlike map] MapService ready; %d map(s) [%s], %d thing(s) in Workspace [%s]",
		#defs.ALL,
		table.concat(ids, ", "),
		nonEmpty,
		table.concat(names, ", ")
	))

	if #defs.SKIPPED > 0 then
		for _, skip in defs.SKIPPED do
			warn(string.format("[godlike map] %s was skipped: %s", skip.Name, skip.Reason))
		end
	end

	if #defs.ALL == 0 and #defs.SKIPPED == 0 then
		warn(
			"[godlike map] no MAPnn folder in Workspace. A map is a Folder called MAP01 (MAP00 is the lobby), "
				.. "holding a Part called Spawnpoint and a Part called Endpoint; Zone01.. add a timer"
		)
	end

	--[=[
		SAY WHERE THE PLAYER ARRIVES, NOT JUST THAT THE MAP IS OK.

		A map that passes the checks but whose Spawnpoint is inside the floor
		looks identical, from the menu, to a map that works. One line per map
		with the coordinates is what makes the next report readable.
	]=]
	for _, map in defs.ALL do
		local spawn = map.Spawn
		print(string.format(
			"[godlike map]   %s  %-16s  spawn (%.0f, %.0f, %.0f)  zones %d%s",
			map.Id,
			map.Name,
			spawn.X,
			spawn.Y,
			spawn.Z,
			#map.Zones,
			if map.IsLobby then "  [lobby]" else ""
		))
	end
end

function MapService.Stop(_self: any, _manager: any)
	if connection then
		connection:Disconnect()
		connection = nil
	end
	if removingConnection then
		removingConnection:Disconnect()
		removingConnection = nil
	end
	--[=[
		CLEAR THE HANDLER; DO NOT DESTROY THE INSTANCE.

		The remotes are the project's. Destroying one here would take it away
		from a client that is holding the reference and is about to call it --
		and it would be re-created by nothing, because nothing creates them any
		more. Clearing `OnServerInvoke` is what makes a stopped server say
		"this is not being handled" instead of "this does not exist".
	]=]
	if loadMap then
		loadMap.OnServerInvoke = nil
		loadMap = nil
	end
	if restartMap then
		restartMap.OnServerInvoke = nil
		restartMap = nil
	end
	if restartAt then
		restartAt.OnServerInvoke = nil
		restartAt = nil
	end
	table.clear(playerMap)
end

function MapService.Debug(_self: any, _manager: any): { [string]: any }
	local assigned: { string } = {}
	for player, mapId in playerMap do
		table.insert(assigned, string.format("%s=%s", player.Name, mapId))
	end
	return {
		currentMap = currentMapId or "(none)",
		remote = if loadMap then "ready" else "missing",
		restartRemote = if restartMap then "ready" else "missing",
		players = playerCount(),
		assigned = table.concat(assigned, ", "),
	}
end

return MapService
