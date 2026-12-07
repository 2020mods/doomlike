--!strict

--[=[
	THE CLIENT BOOTSTRAP. The whole of it -- about a hundred lines, most of them
	the manifest.

	This file used to be 1019 lines. It killed the stock player module, created
	two controllers, wired them together, built four GUIs, ran the deploy
	sequence, ran the self-check, ran the dump, and owned the action summary. It
	was the reason every bug in this project took an afternoon: the place to
	look was always here, and "here" was everything.

	WHAT IS LEFT.

	A manifest, and a call to the initializer. Everything else is a module that
	declares what it needs.

	WHERE IT LIVES NOW.

	`StarterPlayerScripts`, not `StarterCharacterScripts`. The old justification
	was that the controller needs the Humanoid before its first tick -- but the
	controllers take the character in `AttachCharacter`, and Movements/Camera
	subscribe to `CharacterAdded`, so that justification stopped being true some
	time ago and this file was still re-running on every respawn as a result.
	Moving it is what makes the GUI duplication impossible rather than merely
	prevented.
]=]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Core = Shared:WaitForChild("core")

local Bootstrap = require(Core:WaitForChild("Bootstrap"))
local Initializer = require(Core:WaitForChild("Initializer"))
local DebugMenu = require(Core:WaitForChild("DebugMenu"))

--[=[
	THE MANIFEST.

	Every module the client runs, in any order -- the manager sorts by
	Dependencies. Reading this list is now the answer to "what does the client
	do", which was previously a question you answered by reading 1019 lines.
]=]
local modules = {}

--[=[
	ADD A MODULE TO THE MANIFEST.

	It does NOT stamp `module.Name = name`. Fifteen data modules end with
	`return table.freeze(...)`, and writing to a frozen table raises "attempt to
	modify a readonly table" at this line -- which is what took the whole client
	down, with a stack that pointed here and named nothing.

	Bootstrap already records the name it loaded the module under; the
	initializer passes that to `register` as a parameter. Nothing writes to a
	module from outside.
]=]
local function add(folder: Instance, name: string, required: { string }?)
	local module = Bootstrap.requireModule(folder, name, required)
	table.insert(modules, module)
	return module
end

--[=[
	ENGINE ADAPTERS.

	These wrap a stock Roblox thing and are pure: no state, no lifecycle. They
	are here because the modules above them depend on them by name.
]=]
add(Shared:WaitForChild("core"), "GameMode")
add(Shared:WaitForChild("config"), "CameraConfig")
add(Shared:WaitForChild("config"), "MovementConfig")
add(Shared:WaitForChild("config"), "MovementProfiles")
add(Shared:WaitForChild("movement"), "CollisionWorld")
add(Shared:WaitForChild("movement"), "GoldSrcMovement")
add(Shared:WaitForChild("movement"), "GoldSrcPlayerMove")

local clientRoot = script.Parent
add(clientRoot:WaitForChild("movement"), "CollisionAdapter")
add(clientRoot:WaitForChild("movement"), "CharacterBody")
add(clientRoot:WaitForChild("movement"), "CharacterCollider")
add(clientRoot:WaitForChild("movement"), "MovementSystem")
add(clientRoot:WaitForChild("camera"), "CameraController")

-- UI. These are factories, not services: they expose `new` and the modules
-- that own a screen call it.
add(Shared:WaitForChild("core"), "UiRegistry")
add(clientRoot:WaitForChild("ui"), "Menu")
add(clientRoot:WaitForChild("ui"), "DebugHudPanel")
add(clientRoot:WaitForChild("ui"), "Automap")
add(clientRoot:WaitForChild("ui"), "LeaderboardPanel")

--[=[
	THE DATA MODULES, WIRED IN EXPLICITLY.

	These are definitions -- a weapon table, an enemy table, the UI strings.
	Nothing in the running game reads them yet: combat and inventory are not
	built. They were sitting in ReplicatedStorage with no consumer, which is the
	state the whole reorganisation is meant to end -- "everything lies in a big
	folder and you cannot tell who talks to whom".

	Registering them does two things: the manifest answers "what data exists"
	without opening a folder, and the manager reports them in the graph and in
	Debug(), so a future consumer finds them by name through `manager:get`
	instead of through another `require(script.Parent...)`.

	They are registered on the SERVER manifest too, because a server-side
	consumer (damage, pickups) is the more likely first one.
]=]
for _, name in { "WeaponData", "EnemyData", "DifficultyData", "PickupData", "PlayerData", "LevelData_MAP01", "LevelData_MAP02" } do
	add(Shared:WaitForChild("data"), name)
end
for _, name in { "WeaponConfig", "EnemyConfig", "UiConfig" } do
	add(Shared:WaitForChild("config"), name)
end
add(Shared:WaitForChild("config"), "ScaleConfig")
add(Shared:WaitForChild("util"), "MathUtil")

-- Diagnostics.
add(Shared:WaitForChild("diagnostics"), "PlaceDump")
add(Shared:WaitForChild("diagnostics"), "ActionLog")

--[=[
	THE CLIENT'S SERVICES, IN DEPENDENCY ORDER FOR READABILITY.

	Split by role, the way ASDCore splits its tree -- `ui/` holds widgets that
	only draw, `services/` holds modules that own a piece of the session,
	`core/` and `movement/` and `camera/` hold the machinery. A file's folder
	answers "what kind of thing is this" before you open it.

	Diagnostics lives in core/ because it owns the session lifecycle -- the
	self-check, the dump, the action summary -- rather than being one service
	among several.

	The manager does not care about this order; it sorts by Dependencies. The
	order here is for the human reading the manifest.
]=]
--[=[
	THE MAP DEFINITIONS, BECAUSE THE MENU IS THE LIST OF THEM.

	`Menu` requires MapDefs and MapKit to render the map list -- it is the one
	widget that shows data rather than owning a screen's behaviour. Neither was
	in this manifest: `Menu` is registered by name and required its own
	dependencies by path, so nothing here ever noticed, and the menu would have
	failed on the first frame with "MapDefs is not a valid member".

	The server loads the same files for the builder. Both sides naming them is
	honest: a map definition is shared data, and the client needs it to draw a
	list even though it never builds geometry.
]=]
local mapsFolder = Shared:WaitForChild("maps")
for _, name in { "MapKit", "MapDefs", "Map01", "Map02", "Parkour01" } do
	table.insert(modules, Bootstrap.requireModule(mapsFolder, name))
end

for _, module in Bootstrap.loadManifest(clientRoot:WaitForChild("services")) do
	table.insert(modules, module)
end
for _, module in Bootstrap.loadManifest(clientRoot:WaitForChild("core")) do
	table.insert(modules, module)
end

local manager = Initializer.client(modules)

--[=[
	THE SELF-CHECK RUNS FROM Diagnostics, WHICH IS A MODULE.

	Nothing here prints on success beyond one line. The previous bootstrap
	printed a banner, a dump and a checklist on every respawn, because it ran on
	every respawn. It now runs once per session.
]=]
local failures = manager:failures()
if #failures > 0 then
	warn(string.format("[godlike] client started with %d module failure(s):", #failures))
	print(DebugMenu.run(manager, "state"))
else
	print(string.format("[godlike] client: %d modules started", #manager:list()))
end

--[=[
	THE DEBUG HANDLE.

	`_G.GodlikeClient` is the single thing to type in the Command Bar during a
	play-test. It exposes the manager and the three debug commands, so the
	answer to "what is running" is one call rather than a search through Output.
]=]
_G.GodlikeClient = {
	manager = manager,
	graph = function()
		print(DebugMenu.run(manager, "graph"))
	end,
	debug = function()
		print(DebugMenu.run(manager, "debug"))
	end,
	state = function()
		print(DebugMenu.run(manager, "state"))
	end,
	dump = function()
		manager:get("Diagnostics").runDump("command bar, by hand")
	end,
}
