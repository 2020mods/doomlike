--!strict

--[=[
	THE SERVER BOOTSTRAP. The whole of it.

	It used to be three `.server` scripts, each of which found its own
	dependencies by walking the Explorer and each of which started running the
	moment it was loaded. Nothing said what order they wanted, so the order was
	whatever Rojo happened to replicate first.

	Now there is one initializer and a manifest. Every module declares its own
	name and its own dependencies, the manager sorts them, and this file only
	has to know WHICH modules exist -- not how they relate, not what order they
	need.

	WHERE THE MODULES COME FROM.

	`ReplicatedStorage.Shared` -- the same tree the client sees. One copy of the
	module, not a server copy and a client copy. A module that runs on both sides
	is written for the side that requires it, and the ones that cannot (because
	they touch Players) are only in the server manifest.
]=]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Core = Shared:WaitForChild("core")

local Bootstrap = require(Core:WaitForChild("Bootstrap"))
local Initializer = require(Core:WaitForChild("Initializer"))
local DebugMenu = require(Core:WaitForChild("DebugMenu"))

--[=[
	THE MANIFEST.

	Order here does not matter -- the manager sorts by Dependencies. What
	matches is the SET: the map pipeline, the services that use it, and the
	gameplay modules. A module that is not listed does not run, which is the
	other half of the old problem: previously any `.server` script in the tree
	ran whether or not anything wanted it.
]=]
local modules = {}

-- The map pipeline. These are plain data modules with a Name bolted on; they
-- have no Init of their own because they are definitions, not services.
local mapsFolder = Shared:WaitForChild("maps")
for _, name in { "MapKit", "MapDefs", "Map01", "Map02", "Parkour01", "MapPlan", "MapReport", "MapParts" } do
	local module = Bootstrap.requireModule(mapsFolder, name)
	--[=[
		DEFINITION MODULES GET A NAME, NOT A LIFECYCLE.

		A map is a table of rooms. It has nothing to start. Wrapping it means
		the manager can order it, report it, and hand it to MapDefs by name --
		without every data file having to carry empty Init/Start functions.
	]=]
	table.insert(modules, module)
end

--[=[
	THE CONFIG THE SERVER'S SERVICES DEPEND ON.

	PhysicsService declares `Dependencies = { "MovementConfig" }` and the
	manifest never loaded it. That is not a subtle bug: the manager reported
	"no module called MovementConfig" at boot, twice (once per visit through
	the map pipeline), and the server came up with PhysicsService dead. Nobody
	noticed because the offline tests run the manager on fake modules and the
	structure test looked at the client's manifest only.

	The client has always loaded these; the server inherited the data modules
	and not the config. Both sides now name what they need.
]=]
for _, name in { "ScaleConfig", "MovementConfig", "MovementProfiles" } do
	local module = Bootstrap.requireModule(Shared:WaitForChild("config"), name)
	table.insert(modules, module)
end

for _, module in Bootstrap.loadManifest(Shared:WaitForChild("services")) do
	table.insert(modules, module)
end

local manager = Initializer.server(modules)

--[=[
	ONE LINE OF OUTPUT, AND ONLY WHEN SOMETHING IS WRONG.

	The old server scripts printed a banner each. Three banners on every boot is
	noise the player never reads. The self-check is explicit instead: the graph
	is printed when someone asks for it, and a failure is printed always.
]=]
local failures = manager:failures()
if #failures > 0 then
	warn(string.format("[godlike] server started with %d module failure(s):", #failures))
	print(DebugMenu.run(manager, "state"))
else
	print(string.format("[godlike] server: %d modules started", #manager:list()))
end

--[=[
	THE DEBUG ENTRY POINT.

	A single binding for "something is wrong on the server, show me the graph".
	It goes through DebugMenu so the same string command the Command Bar uses
	works here too.
]=]
_G.GodlikeServer = {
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
}
