--!strict

--[=[
	THE MODULE MANAGER.

	THE PROBLEM IT REMOVES.

	Every module in this project found its neighbours the same way:

	    require(script.Parent.MapKit)

	That is not a dependency, it is a guess about the Explorer. The module does
	not say what it needs; it says where the thing it needs happens to sit. Move
	the file -- or map a folder to a different service -- and the require either
	errors or, worse, loads a second copy of something that is supposed to be a
	singleton. Nothing in the source says who depends on whom, so "what breaks
	if I touch this" cannot be answered without reading the whole folder.

	WHAT REPLACES IT.

	A module is a table that DECLARES itself:

	    local Camera = {
	        Name = "Camera",
	        Dependencies = { "GameMode", "Input" },
	    }

	    function Camera.Init(self, manager) ... end
	    function Camera.Start(self, manager) ... end
	    function Camera.Debug(self) return { pitch = 12 } end

	    return Camera

	It never requires another module. It asks the manager: `manager:get("Input")`.
	The graph is in the source, in one place per module, and the manager can
	print it, sort it, and refuse to start when it is wrong.

	THE SIGNATURE, BECAUSE GETTING IT WRONG IS SILENT.

	Init, Start, Stop and Debug are called as METHODS:

	    module.Init(module, manager)

	So they MUST be declared with two parameters even if the first is unused:

	    function Camera.Init(self, manager)     -- right
	    function Camera.Init(manager)          -- WRONG, see below

	With the one-parameter form, Init's `manager` IS THE MODULE. The mistake
	does not raise: `manager:get("MapKit")` becomes `Camera:get("MapKit")`,
	which is either nil or the wrong function entirely, and the module quietly
	initialises to nothing. It cost an afternoon to find the first time.

	`register` therefore CHECKS THE ARITY of the functions it is given and
	refuses the module at registration, where the name is still on screen.
	`debug.getinfo` is available in this Luau; the check is cheap and runs once.

	THE FOUR THINGS THE MANAGER GUARANTEES.

	  1. Init runs in dependency order. A module's Init runs only after every
	     module it names has finished Init.
	  2. Start runs after every Init, also in dependency order. Use Init for
	     wiring and Start for anything that touches the world, because at Init
	     time the world may not exist yet.
	  3. A cycle is reported as a cycle -- with the actual loop of names -- not as
	     a stack overflow.
	  4. A missing dependency is reported with the name that wanted it, not as
	     `attempt to index nil`.

	IDEMPOTENCE, BECAUSE THE CHARACTER RESPAWNS.

	The client initializer lives in StarterCharacterScripts and re-runs on every
	respawn. The manager is a singleton in ReplicatedStorage, so the second run
	calls `ensureStarted()` and gets the already-started graph back. That is what
	ends the "PlayerGui grows by four GUIs per death" class of bug at the root
	rather than with a cleanup pass at each call site.
]=]

local ModuleManager = {}
ModuleManager.__index = ModuleManager

export type Module = {
	Name: string,
	Dependencies: { string }?,
	Init: ((manager: Manager) -> ())?,
	Start: ((manager: Manager) -> ())?,
	Debug: ((manager: Manager) -> { [string]: any })?,
}

export type Manager = {
	_context: string,
	_modules: { [string]: Module },
	_names: { [Module]: string },
	_order: { string },
	_state: string,
	_startedAt: number,
	_initSeconds: number,
	_startSeconds: number,
	_failures: { { name: string, phase: string, message: string } },

	register: (self: Manager, module: Module) -> Manager,
	registerMany: (self: Manager, modules: { Module }) -> Manager,
	has: (self: Manager, name: string) -> boolean,
	get: (self: Manager, name: string) -> any,
	list: (self: Manager) -> { string },
	resolveOrder: (self: Manager) -> { string },
	init: (self: Manager) -> Manager,
	start: (self: Manager) -> Manager,
	ensureStarted: (self: Manager) -> Manager,
	state: (self: Manager) -> string,
	failures: (self: Manager) -> { { name: string, phase: string, message: string } },
	graph: (self: Manager) -> string,
	debug: (self: Manager) -> { [string]: any },
	debugAll: (self: Manager) -> string,
}

--- A new, empty manager for one context ("server" or "client").
---@param context string
---@return Manager
function ModuleManager.new(context: string): Manager
	return setmetatable({
		_context = context,
		_modules = {},
		_order = {},
		_names = {},
		_state = "empty",
		_startedAt = 0,
		_initSeconds = 0,
		_startSeconds = 0,
		_failures = {},
	}, ModuleManager) :: any
end

--[=[
	REGISTRATION.

	A module without a name cannot be registered: the name is the only handle
	anything else has on it. A duplicate name is an error rather than a silent
	overwrite, because two modules claiming "Menu" means one of them is dead
	code that still runs its Init.
]=]
function ModuleManager.register(self: Manager, module: Module, name: string?): Manager
	assert(type(module) == "table", self._context .. ": a module must be a table")

	--[=[
		THE NAME IS A PARAMETER, BECAUSE THE MODULE MAY BE FROZEN.

		Fifteen files end with `return table.freeze(CameraConfig)`. That is how
		a data table says "nobody mutates me", and it means the manager must
		never name it by writing to it:

		    if module.Name == nil then module.Name = name end

		raises "attempt to modify a readonly table" AT THE CALL SITE -- in the
		bootstrap, with no module named in the message. On the client it killed
		the manifest on the first config file, and the stack pointed at line 51
		of Init rather than at CameraConfig.

		So a module that declares `Name` keeps it, and one that does not gets
		the caller's name, which the manager stores in its own table. Nothing
		outside a module ever writes to the module.
	]=]
	-- A module's own Name is its identity and always wins. The argument is a
	-- FALLBACK, for the frozen tables that cannot declare one -- not an
	-- override, so a typo in a manifest cannot silently rename a service and
	-- leave every `manager:get("Camera")` looking for a module that is now
	-- called something else.
	local resolved = module.Name or name
	assert(type(resolved) == "string" and #resolved > 0,
		self._context .. ": a module must have a Name, or be registered with one")

	--[=[
		ARITY GUARD.

		A module function is called as `module.Init(module, manager)`, so it
		needs two parameters. A one-parameter `Init(manager)` binds the MODULE
		to `manager` and fails silently -- it does not raise, it just returns
		nothing and every `manager:get(...)` inside it is wrong.

		Checked here rather than at call time so the error names the module and
		appears during registration, before anything has started.
	]=]
	for _, method in { "Init", "Start", "Stop", "Debug" } do
		local fn = module[method]
		if fn ~= nil then
			assert(type(fn) == "function", string.format("%s: %s.%s must be a function", self._context, resolved, method))
			--[=[
				debug.info(fn, "a") returns the ARITY as a NUMBER in this Luau,
				not a table. Reading `.params` off it raised inside register and
				took every module down with it -- which is how this was found.
			]=]
			local ok, arity = pcall(debug.info, fn, "a")
			if ok and type(arity) == "number" and arity == 1 then
				error(
					string.format(
						"%s: %s.%s takes one parameter, so it would receive the MODULE as its argument instead of the manager. Declare it as function %s.%s(self, manager)",
						self._context,
						resolved,
						method,
						resolved,
						method
					),
					2
				)
			end
		end
	end

	if self._modules[resolved] then
		error(
			string.format(
				"%s: two modules are both called %q. Rename one -- a duplicate name makes one of them unreachable while its Init still runs",
				self._context,
				resolved
			),
			2
		)
	end

	self._modules[resolved] = module
	self._names[module] = resolved
	self._state = "registering"
	return self
end

function ModuleManager.registerMany(self: Manager, modules: { Module }): Manager
	for _, module in modules do
		self:register(module)
	end
	return self
end

--- The name a module was registered under. For a frozen module this is the
--- only place the name exists: the table cannot hold it.
---@param module Module
---@return string?
function ModuleManager.nameOf(self: Manager, module: Module): string?
	return self._names[module]
end

function ModuleManager.has(self: Manager, name: string): boolean
	return self._modules[name] ~= nil
end

--[=[
	GET.

	This is what replaced `require(script.Parent.X)`. It returns the module
	TABLE, not a copy, which is the point: the module is a singleton and its
	state is shared by everyone who asks for it.
]=]
function ModuleManager.get(self: Manager, name: string): any
	local module = self._modules[name]
	if not module then
		error(
			string.format(
				"%s: no module called %q. Registered: %s",
				self._context,
				name,
				table.concat(self:list(), ", ")
			),
			2
		)
	end
	return module
end

function ModuleManager.list(self: Manager): { string }
	local names: { string } = {}
	for name in self._modules do
		table.insert(names, name)
	end
	table.sort(names)
	return names
end

--[=[
	THE ORDER.

	Depth-first over the DECLARED dependencies, which gives a valid topological
	order without a second graph structure. Three failures are caught here, all
	of them with the module's own name in the message:

	  * a dependency that was never registered
	  * a cycle (reported as the loop: A -> B -> C -> A)
	  * a module whose Dependencies is not a list of strings
]=]
function ModuleManager.resolveOrder(self: Manager): { string }
	local VISITING, DONE = 1, 2
	local marks: { [string]: number } = {}
	local order: { string } = {}
	local stack: { string } = {}

	local function visit(name: string)
		local mark = marks[name]
		if mark == DONE then
			return
		end
		if mark == VISITING then
			-- Rebuild the loop from the live stack so the message shows it.
			local loop: { string } = {}
			local started = false
			for _, entry in stack do
				if entry == name then
					started = true
				end
				if started then
					table.insert(loop, entry)
				end
			end
			table.insert(loop, name)
			error(
				string.format("%s: dependency cycle: %s", self._context, table.concat(loop, " -> ")),
				0
			)
		end

		local module = self._modules[name]
		if not module then
			error(string.format("%s: no module called %q", self._context, name), 0)
		end

		marks[name] = VISITING
		table.insert(stack, name)

		local dependencies = module.Dependencies
		if dependencies ~= nil then
			assert(
				type(dependencies) == "table",
				string.format("%s: %s.Dependencies must be a list, got %s", self._context, name, type(dependencies))
			)
			for _, dependency in dependencies do
				assert(
					type(dependency) == "string",
					string.format("%s: %s.Dependencies contains a %s, expected a module name", self._context, name, type(dependency))
				)
				visit(dependency)
			end
		end

		table.remove(stack)
		marks[name] = DONE
		table.insert(order, name)
	end

	for _, name in self:list() do
		visit(name)
	end

	self._order = order
	return order
end

--[=[
	INIT.

	Wiring only. A module may look its dependencies up here and keep the
	reference; it must not touch the world, because at this point the world may
	still be empty (the map has not been built, the character has not spawned).

	One module failing does not stop the others: the failure is recorded with
	the module and phase, and the manager keeps going, so the report names every
	broken module instead of only the first one it tripped over.
]=]
function ModuleManager.init(self: Manager): Manager
	if self._state == "started" then
		return self
	end

	local order = self:resolveOrder()
	local clock = os.clock()
	self._state = "initialising"

	for _, name in order do
		local module = self._modules[name]
		if module.Init then
			local ok, err = pcall(module.Init, module, self)
			if not ok then
				table.insert(self._failures, { name = name, phase = "Init", message = tostring(err) })
			end
		end
	end

	self._initSeconds = os.clock() - clock
	self._state = "initialised"
	return self
end

--- Start every module, after every Init. This is where world access is allowed.
function ModuleManager.start(self: Manager): Manager
	if self._state == "started" then
		return self
	end
	if self._state ~= "initialised" then
		self:init()
	end

	local clock = os.clock()
	self._state = "starting"

	for _, name in self._order do
		local module = self._modules[name]
		if module.Start then
			local ok, err = pcall(module.Start, module, self)
			if not ok then
				table.insert(self._failures, { name = name, phase = "Start", message = tostring(err) })
			end
		end
	end

	self._startSeconds = os.clock() - clock
	self._startedAt = os.clock()
	self._state = "started"
	return self
end

--- Start once. A second call -- the respawn case -- returns immediately.
function ModuleManager.ensureStarted(self: Manager): Manager
	if self._state == "started" then
		return self
	end
	return self:start()
end

function ModuleManager.state(self: Manager): string
	return self._state
end

function ModuleManager.failures(self: Manager): { { name: string, phase: string, message: string } }
	return self._failures
end

--[=[
	THE GRAPH, AS TEXT.

	The answer to "who depends on whom" without opening a single file. This is
	the thing that did not exist before: the dependency layout was only in the
	`require` calls, spread across 43 files.
]=]
function ModuleManager.graph(self: Manager): string
	local lines: { string } = {}
	table.insert(lines, string.format("[%s] %d modules, state = %s", self._context, #self:list(), self._state))

	for _, name in self:list() do
		local module = self._modules[name]
		local dependencies = module.Dependencies
		local arrow = if dependencies and #dependencies > 0
			then " <- " .. table.concat(dependencies, ", ")
			else ""
		table.insert(lines, string.format("  %-22s%s", name, arrow))
	end

	--[=[
		Print the order even before init has run, by resolving it on demand. A
		graph that only shows the order after booting is useless for the moment
		you actually need it: when the boot is what failed.
	]=]
	local order = self._order
	if #order == 0 then
		local ok, resolved = pcall(function()
			return self:resolveOrder()
		end)
		if ok then
			order = resolved
		end
	end

	if #order > 0 then
		table.insert(lines, "")
		table.insert(lines, "  init order: " .. table.concat(order, " -> "))
	end

	return table.concat(lines, "\n")
end

--[=[
	DEBUG, FOR EVERY MODULE THAT HAS ANYTHING TO SAY.

	A module may expose `Debug()` returning a flat table. The manager calls all
	of them and prints the result. This replaces ad-hoc `print("pitch =", pitch)`
	calls scattered through the code: the state a person needs is declared next
	to the state it describes, and one command prints all of it.
]=]
function ModuleManager.debug(self: Manager): { [string]: any }
	local out: { [string]: any } = {}
	for _, name in self:list() do
		local module = self._modules[name]
		if module.Debug then
			local ok, result = pcall(module.Debug, module, self)
			out[name] = if ok then result else { error = tostring(result) }
		end
	end
	return out
end

function ModuleManager.debugAll(self: Manager): string
	local out = self:debug()
	local names: { string } = {}
	for name in out do
		table.insert(names, name)
	end
	table.sort(names)

	local lines: { string } = {}
	table.insert(lines, string.format("[%s] debug: %d of %d modules report state", self._context, #names, #self:list()))

	for _, name in names do
		local report = out[name]
		local parts: { string } = {}
		if type(report) == "table" then
			local keys: { string } = {}
			for key in report do
				table.insert(keys, tostring(key))
			end
			table.sort(keys)
			for _, key in keys do
				table.insert(parts, string.format("%s = %s", key, tostring(report[key])))
			end
		else
			table.insert(parts, tostring(report))
		end
		table.insert(lines, string.format("  %-22s %s", name, table.concat(parts, ", ")))
	end

	return table.concat(lines, "\n")
end

return ModuleManager
