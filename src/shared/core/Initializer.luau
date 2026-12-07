--!strict

--[=[
	THE INITIALIZER.

	The only place a manager is created for a context, and the only place that
	decides the order of registration. Callers get the started manager back:

	    local runtime = Initializer.client(modules)

	WHEN IT IS EXACTLY THIS SMALL.

	The initializer does four things and nothing else: dedupe the list, register,
	init, start. Everything that could be a policy -- ordering, cycle detection,
	failure isolation, the debug sweep -- lives in the manager, because it is the
	same for both contexts and belongs in one place.

	INIT vs START, RESTATED BECAUSE IT IS THE EASY MISTAKE.

	Init is for wiring: looking dependencies up and keeping the reference. Start
	is for the world: creating GUIs, connecting inputs, spawning parts. A module
	that connects to RunService in Init will fire before the graph is ready and
	before the world exists, and the failure looks like "nothing happens" rather
	than like a crash.

	WHY THE MODULE LIST IS AN ARGUMENT.

	The initializer must not know what the modules are. The bootstrap owns that
	list, so the manifest is readable in one file per context, and the initializer
	stays a five-line program that can be tested with three fake modules.
]=]

local ModuleManager = require(script.Parent.ModuleManager)
local Bootstrap = require(script.Parent.Bootstrap)

local Initializer = {}

-- The live managers. A client that re-runs its bootstrap on respawn must get the
-- same manager back -- a second one would register a second copy of every module
-- and start a second camera.
local managers: { [string]: ModuleManager.Manager } = {}

local function boot(context: string, modules: { ModuleManager.Module }): ModuleManager.Manager
	local existing = managers[context]
	if existing and existing:state() == "started" then
		return existing
	end

	local manager = existing or ModuleManager.new(context)
	managers[context] = manager

	for _, module in modules do
		--[=[
			THE NAME COMES FROM THE LOADER FOR A FROZEN MODULE.

			`return table.freeze(CameraConfig)` means the module cannot be told
			its own name -- the assignment raises, and it raises HERE, in the
			bootstrap, naming no file. Bootstrap records the name it loaded the
			module under (it is the file name), so registration passes it
			alongside instead of writing into the module.

			A module that declares `Name` keeps it: that is how services are
			written, and it lets the same table be registered under a chosen
			name in a test.
		]=]
		local name = module.Name or Bootstrap.nameOf(module)
		if name == nil then
			manager:register(module)
		elseif not manager:has(name) then
			manager:register(module, name)
		end
	end

	manager:init()
	manager:start()
	return manager
end

--- The server graph.
---@param modules { ModuleManager.Module }
---@return ModuleManager.Manager
function Initializer.server(modules: { ModuleManager.Module }): ModuleManager.Manager
	return boot("server", modules)
end

--- The client graph. Safe to call twice: the second call returns the running
--- manager instead of building a second one.
---@param modules { ModuleManager.Module }
---@return ModuleManager.Manager
function Initializer.client(modules: { ModuleManager.Module }): ModuleManager.Manager
	return boot("client", modules)
end

--- The manager for a context, if it has been booted. Used by the debug commands
--- that live outside the bootstrap.
---@param context string
---@return ModuleManager.Manager?
function Initializer.get(context: string): ModuleManager.Manager?
	return managers[context]
end

--- Tear everything down. Server only: the client's manager deliberately
--- survives respawns, and shutting it down on the way out would mean the
--- respawn had to rebuild what the previous character already paid for.
function Initializer.shutdown(context: string)
	local manager = managers[context]
	if not manager then
		return
	end
	for _, name in manager:list() do
		local module = manager:get(name)
		if module.Stop then
			pcall(module.Stop, module, manager)
		end
	end
	managers[context] = nil
end

return Initializer
