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

--[=[
	THE MAP LIST.

	One module: ten rows, each with an id, a title and a Spawn CFrame. The
	builder that used to sit here -- MapKit, MapPlan, MapParts, MapReport and
	three hand-written maps -- is gone. Maps are made in the place now, and
	choosing one teleports the player to its plot instead of building it.

	It still goes through the manager rather than a `require`, because MapService
	declares it as a dependency and the manager is what proves the dependency
	exists before the first deploy.
]=]
local MapDefs = Bootstrap.requireModule(Shared:WaitForChild("maps"), "MapDefs")
table.insert(modules, MapDefs)

--[=[
	THE CONFIG THE SERVER'S OWN SERVICES READ.

	PhysicsService declares MovementConfig as a dependency; MapPlan used to read
	ScaleConfig and MovementProfiles, and the map pipeline is gone but the
	gravity scale is not. These are named here rather than discovered, so the
	manager can refuse a boot in which one is missing instead of failing three
	layers down.
]=]
for _, name in { "ScaleConfig", "MovementConfig", "MovementProfiles" } do
	table.insert(modules, Bootstrap.requireModule(Shared:WaitForChild("config"), name))
end

-- Settings persistence has no dependencies and publishes the remote the
-- client waits for. It goes in explicitly so the manifest says what it is,
-- not merely that something in the services folder happened to load.
table.insert(modules, Bootstrap.requireModule(Shared:WaitForChild("services"), "SettingsServer"))

-- The remote boundary, registered before the services that declare it as a
-- dependency -- the manager sorts, but the manifest should read in order.
table.insert(modules, Bootstrap.requireModule(Shared:WaitForChild("services"), "Remotes"))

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
