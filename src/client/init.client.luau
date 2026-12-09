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

--[=[
	`script` IS THE FOLDER. NOT `script.Parent`.

	Rojo's `init` convention makes this file the class the folder would
	otherwise have had: `Client` becomes a LocalScript and the modules beside
	this file become its CHILDREN. So the folder's contents are reached through
	`script`, and `script.Parent` is `StarterPlayerScripts`.

	This is the exact mistake the previous rename introduced and did not finish.
	`script.Parent:WaitForChild("movement")` asked StarterPlayerScripts for a
	child that is inside this script, and the line below is the one that
	reported it:

	    Infinite yield possible on 'PlayerScripts:WaitForChild("movement")'

	It is worth stating plainly because `script.Parent` looks more like "the
	folder" than `script` does, and it is the version a reader will guess.
]=]
local clientRoot = script
add(clientRoot:WaitForChild("movement"), "CollisionAdapter")
add(clientRoot:WaitForChild("movement"), "CharacterBody")
add(clientRoot:WaitForChild("movement"), "CharacterCollider")
add(clientRoot:WaitForChild("movement"), "MovementSystem")
add(clientRoot:WaitForChild("camera"), "CameraController")

--[=[
	THE MAP LIST, BECAUSE THE MENU IS THE LIST OF IT.

The same rule as the configs: `Menu` requires MapDefs at the top of the file.

	`Menu` requires MapDefs to draw the map rows. It is the one widget that
	shows data rather than owning a screen's behaviour, and the client needs it
	to draw a list even though it never builds geometry -- choosing a map asks
	the server to move the player.
]=]
table.insert(modules, Bootstrap.requireModule(Shared:WaitForChild("maps"), "MapDefs"))
-- The run core: zone splits, the clock, and the finish. Pure, so it can be
-- tested without a place, and required before anything that draws its output.
table.insert(modules, Bootstrap.requireModule(Shared:WaitForChild("maps"), "RunCore"))

--[=[
	CONFIG AND DATA FIRST, BECAUSE THE WIDGETS `require` THEM DIRECTLY.

	THE BUG THIS ORDER EXISTS FOR.

	`SettingsPanel` requires `UiConfig` at the top of the file, and `UiConfig`
	was registered thirty lines LOWER -- after the widget that needs it. The
	widget failed to load, the manager recorded the failure, `SettingsService`
	could not get its panel, and RightShift did nothing at all. Nothing in the
	output mentioned RightShift, settings or the panel; the symptom was a key
	that did not work.

	Why this cannot be declared instead: `Bootstrap.requireModule` requires one
	ModuleScript and cannot know what that script needs. Widgets are not managed
	modules -- they are created by services, so they cannot list `Dependencies`
	-- which makes this order the only declaration there is.
]=]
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
for _, name in { "WeaponConfig", "EnemyConfig", "UiConfig", "UiTheme" } do
	add(Shared:WaitForChild("config"), name)
end
add(Shared:WaitForChild("config"), "ScaleConfig")
add(Shared:WaitForChild("util"), "MathUtil")

--[=[
	`MapService` IS NOT ON THIS MANIFEST, AND MUST NOT COME BACK.

	It was added here for one line -- the game menu's map tab reading `mapOf`
	to answer "which map am I on". It is the SERVER's service, and running
	`Start` on a client does real damage: it destroys the replicated
	`GodlikeLoadMap`, `GodlikeRestartMap` and `GodlikeRestartAt` and recreates
	them without an `OnServerInvoke`, so every deploy and every respawn stops
	working -- on the client's own copy, silently. It also calls `holdPlayer`,
	which is server-only, for every player.

	The map tab does not need it: the client already knows its own map, because
	the menu asked for it and `Run` recorded it. The tab reads that instead.
]=]

-- The settings model. Shared, because the values are validated the same way
-- whoever reads them, and loadable without a place so the rules can be tested
-- offline -- which is where the clamping and the row order are checked.
table.insert(modules, Bootstrap.requireModule(Shared:WaitForChild("settings"), "SettingsCore"))

-- UI. These are factories, not services: they expose `new` and the modules
-- that own a screen call it.
add(Shared:WaitForChild("core"), "UiRegistry")
--[=[
	THE REMOTE BOUNDARY.

	The instance folder comes from `default.project.json`; this module is the
	typed accessor and the single list of what is in it. Registered on both
	sides: the server attaches handlers through it, the client finds remotes
	through it, and neither creates anything.
]=]
add(Shared:WaitForChild("services"), "Remotes")
add(clientRoot:WaitForChild("ui"), "Menu")
add(clientRoot:WaitForChild("ui"), "DebugHudPanel")
add(clientRoot:WaitForChild("ui"), "TimerPanel")
-- The speed/jumps/checkpoint readout. A widget beside the timer, not inside
-- it: the timer stops when a run ends and the speedometer does not.
add(clientRoot:WaitForChild("ui"), "RunHudPanel")
add(clientRoot:WaitForChild("ui"), "Automap")
add(clientRoot:WaitForChild("ui"), "LeaderboardPanel")
-- The settings screen. A widget like the ones above, and a factory for the
-- same reason: SettingsService decides when it exists and what a press means.
add(clientRoot:WaitForChild("ui"), "SettingsPanel")
--[=[
	THE GAME MENU ON THE TILDE, AND THE WEAPON IN THE HAND.

	`GameMenu` is the tabbed page that now owns the settings; `SettingsPanel`
	above is the widget it embeds, so the tab is the same code as the old modal.
	`WeaponPanel` is the viewmodel. Both are factories and both are loaded here
	because a service constructs them by name.
]=]
add(clientRoot:WaitForChild("ui"), "GameMenu")
add(clientRoot:WaitForChild("ui"), "WeaponPanel")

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
