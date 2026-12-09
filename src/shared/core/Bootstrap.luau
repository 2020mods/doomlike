--!strict

--[=[
	LOADING MODULES WITHOUT LYING ABOUT FAILURE.

	THE FAILURE MODE THIS EXISTS FOR.

	Studio has reported this twice, and both times it read like a code bug:

	    GoldSrcPlayerMove module ... is missing required functions
	    attempt to call a nil value

	Neither is a code bug. Both are a Rojo sync problem: the file exists in the
	repository but reached the place empty, or did not reach it at all. A plain
	`require` cannot tell the difference between "this module is broken" and "this
	module is not here yet", so the error appears far from the cause.

	`requireNamed` waits for the file, requires it, and checks that the result is
	a table with the functions the caller needs. When it is not, it says which
	file, which function, and the likely cause -- one line in Output instead of a
	stack trace twenty frames away.

	WHY THE REQUIRE LIST IS DATA.

	The bootstrap used to be a wall of hand-written `requireModule(folder, name,
	{...})` calls, which is how a 1000-line script happens. A module list is data,
	so it lives in the manifest next to the module, and the loader is one loop
	over it.
]=]

local Bootstrap = {}

--[=[
	THE NAME A MODULE WAS LOADED UNDER.

	Fifteen data modules end with `return table.freeze(CameraConfig)`. A frozen
	table cannot be given a field, so "the module knows its own name" is not
	true for them -- and writing to one raises "attempt to modify a readonly
	table" in the CALLER, which is the bootstrap, with nothing naming the file.

	The loader already knows the name: it is the file. Recorded here, keyed
	weakly so requiring the same module twice does not leak, and read back by
	the initializer when it registers.
]=]
local namesByModule: { [any]: string } = setmetatable({}, { __mode = "k" }) :: any

--- The name a module was loaded under, or nil if it was not loaded here.
---@param module any
---@return string?
function Bootstrap.nameOf(module: any): string?
	return namesByModule[module]
end

--[=[
	WAIT FOR A CHILD BY NAME, WITH A MESSAGE A HUMAN CAN ACT ON.

	A bare `WaitForChild(name)` waits forever and says nothing. When a mapping in
	default.project.json is wrong, that is a silent hang, which in a play-test
	looks like the game freezing at startup.
]=]
---@param parent Instance
---@param name string
---@param timeout number?
---@return Instance?
function Bootstrap.waitFor(parent: Instance, name: string, timeout: number?): Instance?
	local existing = parent:FindFirstChild(name)
	if existing then
		return existing
	end
	return parent:WaitForChild(name, timeout or 10)
end

--[=[
	REQUIRE A MODULE AND VERIFY ITS SHAPE.

	`required` is a list of function names the caller will call. An empty list
	means "just require it". The check is deliberately shallow -- it is not a type
	system -- but it catches the two real failures: an empty ModuleScript and a
	module that renamed its API.
]=]
---@param parent Instance
---@param name string
---@param required { string }?
---@return any
function Bootstrap.requireModule(parent: Instance, name: string, required: { string }?): any
	local moduleScript = Bootstrap.waitFor(parent, name)
	if not moduleScript then
		error(
			string.format(
				"[godlike] %s.%s does not exist. The file is in the repository, so this is a Rojo mapping problem: check default.project.json for the folder that should contain it",
				parent:GetFullName(),
				name
			),
			2
		)
	end

	local ok, result = pcall(require, moduleScript :: any)
	if not ok then
		--[=[
			WHAT THIS LINE MAY CLAIM.

			`require` reports only "Requested module experienced an error while
			loading"; the module's own error is printed by the engine one entry
			earlier. This message used to add "if it says 'is not a valid
			member', the file never reached the place -- Rojo sync, not code".
			The first time it was read, the earlier entry was
			`Tahoma is not a valid member of "Enum.Font"`: a wrong name in the
			code, with the file synced perfectly. So it points at the entry
			above and names the one case that does mean a sync problem.
		]=]
		error(
			string.format(
				"[godlike] requiring %s failed: %s. The module's own error is the entry ABOVE this one in Output, with the file and line. Only 'X is not a valid member of <a Folder or a script>' there means a file did not reach the place; anything else is the code",
				moduleScript:GetFullName(),
				tostring(result)
			),
			2
		)
	end

	if type(result) ~= "table" then
		error(
			string.format(
				"[godlike] %s returned %s instead of a table. The ModuleScript is empty or its last line was lost in the sync",
				moduleScript:GetFullName(),
				type(result)
			),
			2
		)
	end

	namesByModule[result] = name

	for _, functionName in required or {} do
		if type(result[functionName]) ~= "function" then
			error(
				string.format(
					"[godlike] %s is missing %q -- the module arrived incomplete. This is the 'is missing required functions' failure: re-sync, the code is not wrong",
					moduleScript:GetFullName(),
					functionName
				),
				2
			)
		end
	end

	return result
end

--[=[
	THE MANIFEST LOADER.

	A manifest is a folder of ModuleScripts, each of which returns a module table
	with a Name. The loader requires every child, checks its shape, and returns
	the list the initializer wants. Files whose name starts with an underscore are
	skipped, so a folder can carry notes or partials without booting them.

	Ordering does not matter here, and that is the point: the manager sorts by
	declared dependencies, so the loader is free to return them in any order.
]=]
---@param folder Instance
---@param required { string }?
---@return { any }
function Bootstrap.loadManifest(folder: Instance, required: { string }?): { any }
	local modules: { any } = {}

	local children = folder:GetChildren()
	table.sort(children, function(a, b)
		return a.Name < b.Name
	end)

	for _, child in children do
		if child:IsA("ModuleScript") and not string.find(child.Name, "^_") then
			local module = Bootstrap.requireModule(child.Parent, child.Name, required)
			namesByModule[module] = child.Name
			table.insert(modules, module)
		end
	end

	return modules
end

return Bootstrap
