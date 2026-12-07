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

local function add(folder: Instance, name: string, required: { string }?)
	local module = Bootstrap.requireModule(folder, name, required)
	if module.Name == nil then
		module.Name = name
	end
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
add(clientRoot:WaitForChild("movement"), "WorldCollisionAdapter")
add(clientRoot:WaitForChild("movement"), "SinglePartBody")
add(clientRoot:WaitForChild("movement"), "R6BodyCollider")
add(clientRoot:WaitForChild("movement"), "GoldSrcController")
add(clientRoot:WaitForChild("camera"), "FirstPersonCameraController")

-- UI. These are factories, not services: they expose `new` and the modules
-- that own a screen call it.
add(clientRoot:WaitForChild("ui"), "UiRegistry")
add(clientRoot:WaitForChild("ui"), "MainMenu")
add(clientRoot:WaitForChild("ui"), "MovementDebugHud")
add(clientRoot:WaitForChild("ui"), "Automap")
add(clientRoot:WaitForChild("ui"), "CustomLeaderboard")

-- Diagnostics.
add(Shared:WaitForChild("diagnostics"), "PlaceDump")
add(Shared:WaitForChild("diagnostics"), "ActionLog")

-- The client's own services, in dependency order for readability. The manager
-- does not care, but a manifest a human reads should be readable.
for _, module in Bootstrap.loadManifest(clientRoot:WaitForChild("modules")) do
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
